#include <Arduino.h>
#include <WiFi.h>
#include <esp_now.h>
#include <esp_wifi.h>
#include <esp_random.h>
#include <Preferences.h>
#include <math.h>
#include "frame.h"
#include "dedup.h"
#include "priority_queue.h"
#include "corridor.h"
#include "trails.h"
#include "sim_walker.h"
#include "gps_gate.h"

// The Guide (ESP32-S3) drives a TFT roster and logs to the onboard SD card.
// Trail Nodes build the same sketch without either.
#if defined(CONFIG_IDF_TARGET_ESP32S3)
#define GUIDE_HW 1
#include <Arduino_GFX_Library.h>
#include <SD_MMC.h>
using fs::File;
#else
#define GUIDE_HW 0
#endif

using namespace mesh;

// Mesh protocol over ESP-NOW as a stand-in radio. One sketch for every board (classic ESP32 and S3).
// Tests the LOGIC only: framing, de-dup, TTL relay, priority queue, corridor check, POLL/STATUS/ACK,
// SOS retry with three-state feedback, passive RSSI logging.
// ESP-NOW timing and range are nothing like LoRa, so do not tune airtime or range here.
//
// Position comes from a SimulatedWalker, not a real GPS, so the whole thing demos indoors where no
// fix is possible. "drift" pushes a node off the trail to trigger the corridor check on demand.
//
// Set each board's node id once over serial (saved to flash): "id 1" for the Guide, 2/3/4 for Trail Nodes.
//
// TEST-ONLY link header: every ESP-NOW payload is [linkSrc:1][Frame...]. linkSrc is the node that just
// transmitted, so "nbr" can fake a chain topology on a desk (only accept frames from listed neighbours).
// A real LoRa link has no such byte; it goes away when the transport is swapped.

constexpr uint8_t WIFI_CHANNEL = 1;
constexpr uint8_t GUIDE_ID = 0x01;
constexpr size_t LINK_HDR = 1;
constexpr size_t MAX_WIRE = LINK_HDR + MAX_FRAME_LEN;
constexpr uint32_t WALK_TICK_MS = 200;
constexpr uint32_t SOS_RETRY_MS = 10000;   // demo pace; the plan's field value is ~30 s
constexpr uint32_t SOS_ACKED_HOLD_MS = 6000;
constexpr uint8_t ROSTER_MAX = 8;

// Onboard LED on both the classic DevKit-C and the Freenove S3. A buzzer would
// share these patterns on the real Trail Node hardware.
constexpr int SOS_LED_PIN = 2;

#if GUIDE_HW
constexpr int TFT_CS_PIN = 21, TFT_DC_PIN = 47, TFT_RST_PIN = 14, TFT_MOSI_PIN = 45, TFT_CLK_PIN = 46;
constexpr int SD_CLK_PIN = 39, SD_CMD_PIN = 38, SD_D0_PIN = 40;
constexpr char LOG_PATH[] = "/trek.csv";
constexpr uint32_t SCREEN_REFRESH_MS = 2000;

#define C_BLACK  0x0000
#define C_WHITE  0xFFFF
#define C_RED    0xF800
#define C_GREEN  0x07E0
#define C_YELLOW 0xFFE0
#define C_ORANGE 0xFD20
#define C_NAVY   0x000F
#define C_MAROON 0x7800
#define C_DGREY  0x2104
#define C_LGREY  0xC618

Arduino_ESP32SPI* tftBus = new Arduino_ESP32SPI(TFT_DC_PIN, TFT_CS_PIN, TFT_CLK_PIN, TFT_MOSI_PIN, GFX_NOT_DEFINED);
Arduino_ILI9341* gfx = new Arduino_ILI9341(tftBus, TFT_RST_PIN);

bool sdReady = false;
bool screenDirty = true;
uint32_t lastScreenMs = 0;
uint32_t loggedRows = 0;

// Everything drawn is cached and compared before redrawing. Repainting the whole
// screen on a timer made it flicker badly, because a full fillScreen blanks the
// panel for ~76 ms every pass. Now only the regions that actually changed repaint.
constexpr int ROW_Y0 = 44;
constexpr int ROW_H = 46;
constexpr int MAX_ROWS = 4;

struct RowSnapshot {
    bool used = false;
    uint8_t id = 0;
    bool outOfPath = false, sos = false, stale = false, flashOn = false;
    uint8_t battery = 0;
    uint32_t ageS = 0;
    int32_t lat6 = 0, lon6 = 0;
    int8_t rssi = 0;

    bool sameAs(const RowSnapshot& o) const {
        return used == o.used && id == o.id && outOfPath == o.outOfPath && sos == o.sos &&
               stale == o.stale && flashOn == o.flashOn && battery == o.battery &&
               ageS == o.ageS && lat6 == o.lat6 && lon6 == o.lon6 && rssi == o.rssi;
    }
};

RowSnapshot rowCache[MAX_ROWS];
char headerCache[64] = "";
char subHeaderCache[64] = "";
bool screenPainted = false;

void logEvent(const char* event, uint8_t srcId, uint16_t seq,
              double lat, double lon, const char* pathState, uint8_t batt, int8_t rssi);
#endif

const uint8_t BROADCAST_MAC[6] = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};

struct RxItem {
    uint8_t data[MAX_WIRE];
    uint8_t len;
    int8_t rssi;
};

struct Stats {
    uint32_t rx = 0, delivered = 0, duplicates = 0, relayed = 0;
    uint32_t tx = 0, txFail = 0, queueDrops = 0, filtered = 0, malformed = 0;
    uint32_t pollsSent = 0, pollsHeard = 0, pollsMissed = 0, statusAcked = 0;
};

// What the person who pressed the button can tell from the LED.
enum class SosState : uint8_t {
    IDLE,      // off
    SENDING,   // fast blink: transmitted, nothing heard back yet
    RELAYED,   // double pulse: a neighbour rebroadcast it, so it is moving
    ACKED,     // solid: the Guide confirmed it
};

struct NodeState {
    bool valid = false;
    double lat = 0.0, lon = 0.0;
    bool outOfPath = false;
    bool sos = false;
    uint8_t battery = 0;
    int8_t rssi = 0;
    uint32_t lastSeenMs = 0;
};

QueueHandle_t rxQueue;
Preferences prefs;
DedupCache dedup;
PriorityQueue txQueue;
Stats stats;

SimulatedWalker walker;
CorridorTracker corridor;
FixQualityGate fixGate;
uint8_t trailIndex = 0;
bool wasOutOfPath = false;
uint32_t lastWalkMs = 0;

uint8_t myId = 0;
uint16_t nextSeq = 0;
uint32_t nextTxAt = 0;

bool nbrAll = true;
uint8_t nbrList[8];
uint8_t nbrCount = 0;

// Guide: poll scheduling and the node roster.
bool trekRunning = false;
uint32_t pollIntervalMs = 15000;
uint32_t nextPollAt = 0;
NodeState roster[ROSTER_MAX];

// Trail node: poll tracking and the pending STATUS reply.
uint32_t statusReplyAt = 0;
uint32_t pollDueAt = 0;
uint16_t lastPollGapS = 0;
uint16_t pendingStatusSeq = 0;
bool awaitingStatusAck = false;

// Trail node: SOS LED state, which settles back to IDLE once the Guide confirms.
SosState sosState = SosState::IDLE;
uint16_t sosSeq = 0;
uint8_t sosRetries = 0;
uint32_t sosNextRetryAt = 0;
uint32_t sosAckedAt = 0;

// The incident itself outlives the LED: being told "we heard you" is not the same
// as no longer needing help, so this stays set until someone stands it down. Every
// STATUS carries it, which is how the Guide's roster clears itself.
bool sosIncidentActive = false;

const char* msgName(MsgType t) {
    switch (t) {
        case MsgType::POLL: return "POLL";
        case MsgType::STATUS: return "STATUS";
        case MsgType::ACK: return "ACK";
        case MsgType::SOS: return "SOS";
        case MsgType::SOS_ACK: return "SOS_ACK";
        case MsgType::CONFIG: return "CONFIG";
        default: return "?";
    }
}

const char* sosStateName(SosState s) {
    switch (s) {
        case SosState::SENDING: return "SENDING (unconfirmed)";
        case SosState::RELAYED: return "RELAYED (not yet ACKed)";
        case SosState::ACKED: return "ACKED by Guide";
        default: return "idle";
    }
}

bool linkAllowed(uint8_t id) {
    if (nbrAll) return true;
    for (uint8_t i = 0; i < nbrCount; i++) {
        if (nbrList[i] == id) return true;
    }
    return false;
}

// Runs on the WiFi task: copy the packet out and return. All real work happens in loop().
void onEspNowRecv(const esp_now_recv_info_t* info, const uint8_t* data, int len) {
    if (len < (int)(LINK_HDR + HEADER_LEN) || len > (int)MAX_WIRE) return;
    RxItem item;
    memcpy(item.data, data, len);
    item.len = (uint8_t)len;
    item.rssi = (info && info->rx_ctrl) ? info->rx_ctrl->rssi : 0;
    xQueueSend(rxQueue, &item, 0);
}

bool sendFrame(const Frame& f) {
    uint8_t wire[MAX_WIRE];
    wire[0] = myId;
    size_t n = f.encode(wire + LINK_HDR, sizeof(wire) - LINK_HDR);
    if (n == 0) return false;
    return esp_now_send(BROADCAST_MAC, wire, n + LINK_HDR) == ESP_OK;
}

// Random pause before the next transmit so neighbours do not all relay in the same instant.
void scheduleJitter(bool sos) {
    uint32_t jitter = sos ? random(0, 30) : random(50, 300);
    uint32_t earliest = millis() + jitter;
    if ((int32_t)(earliest - nextTxAt) > 0) nextTxAt = earliest;
}

bool originate(MsgType t, uint8_t dest, uint8_t ttl, const uint8_t* payload, uint8_t plen) {
    Frame f{};
    f.msgType = t;
    f.srcId = myId;
    f.destId = dest;
    f.seq = nextSeq++;
    f.ttl = ttl;
    f.payloadLen = plen;
    if (plen) memcpy(f.payload, payload, plen);

    // Register our own frame so a neighbour relaying it back is recognised as a duplicate.
    dedup.isDuplicate(myId, f.seq, millis());

    if (!txQueue.push(f)) {
        stats.queueDrops++;
        Serial.printf("[tx] QUEUE FULL: %s seq=%u was NOT queued\n", msgName(t), f.seq);
        return false;
    }
    scheduleJitter(t == MsgType::SOS);
    return true;
}

// STATUS payload: lat, lon (x1e6), pathState, battery, timestamp = 14 bytes.
// pathState is a bitfield: bit0 = off the corridor, bit1 = SOS incident open.
constexpr uint8_t PATH_OUT_BIT = 0x01;
constexpr uint8_t PATH_SOS_BIT = 0x02;

uint8_t buildStatus(uint8_t* out) {
    GeoPoint p = walker.position();
    int32_t lat = (int32_t)llround(p.lat * 1e6);
    int32_t lon = (int32_t)llround(p.lon * 1e6);
    uint32_t ts = millis() / 1000;
    memcpy(out, &lat, 4);
    memcpy(out + 4, &lon, 4);
    out[8] = (corridor.isOutOfPath() ? PATH_OUT_BIT : 0) | (sosIncidentActive ? PATH_SOS_BIT : 0);
    out[9] = 87;
    memcpy(out + 10, &ts, 4);
    return 14;
}

uint8_t buildSos(uint8_t* out) {
    GeoPoint p = walker.position();
    int32_t lat = (int32_t)llround(p.lat * 1e6);
    int32_t lon = (int32_t)llround(p.lon * 1e6);
    memcpy(out, &lat, 4);
    memcpy(out + 4, &lon, 4);
    out[8] = 1;
    return 9;
}

uint8_t buildAck(uint8_t* out, uint8_t ackedSrc, uint16_t ackedSeq) {
    out[0] = ackedSrc;
    memcpy(out + 1, &ackedSeq, 2);
    return 3;
}

// POLL payload: [originId:1][secondsUntilNextPoll:2]. The second field is the
// time-synced wake hint that lets a Trail Node sleep instead of holding RX open.
uint8_t buildPoll(uint8_t* out) {
    uint16_t nextIn = (uint16_t)(pollIntervalMs / 1000);
    out[0] = myId;
    memcpy(out + 1, &nextIn, 2);
    return 3;
}

void rosterUpdate(uint8_t id, const Frame& f, int8_t rssi) {
    if (id == 0 || id >= ROSTER_MAX) return;
    NodeState& n = roster[id];
    n.valid = true;
    n.lastSeenMs = millis();
    n.rssi = rssi;

    if (f.msgType == MsgType::STATUS && f.payloadLen >= 14) {
        int32_t lat, lon;
        memcpy(&lat, f.payload, 4);
        memcpy(&lon, f.payload + 4, 4);
        n.lat = lat / 1e6;
        n.lon = lon / 1e6;
        n.outOfPath = (f.payload[8] & PATH_OUT_BIT) != 0;
        // The node's own view of its incident wins, so standing one down clears it here.
        n.sos = (f.payload[8] & PATH_SOS_BIT) != 0;
        n.battery = f.payload[9];
#if GUIDE_HW
        logEvent("STATUS", id, f.seq, n.lat, n.lon,
                 n.sos ? "SOS" : (n.outOfPath ? "OUT_PATH" : "IN_PATH"), n.battery, rssi);
#endif
    } else if (f.msgType == MsgType::SOS) {
        n.sos = true;
        if (f.payloadLen >= 8) {
            int32_t lat, lon;
            memcpy(&lat, f.payload, 4);
            memcpy(&lon, f.payload + 4, 4);
            n.lat = lat / 1e6;
            n.lon = lon / 1e6;
        }
#if GUIDE_HW
        logEvent("SOS", id, f.seq, n.lat, n.lon, "SOS", n.battery, rssi);
#endif
    }
#if GUIDE_HW
    screenDirty = true;
#endif
}

// The Guide carries a node too, so it belongs on its own roster.
void rosterUpdateSelf() {
    if (myId == 0 || myId >= ROSTER_MAX) return;
    NodeState& n = roster[myId];
    GeoPoint p = walker.position();
    bool changed = n.outOfPath != corridor.isOutOfPath() || !n.valid;
    n.valid = true;
    n.lat = p.lat;
    n.lon = p.lon;
    n.outOfPath = corridor.isOutOfPath();
    n.battery = 92;
    n.rssi = 0;
    n.lastSeenMs = millis();
#if GUIDE_HW
    if (changed) screenDirty = true;
#else
    (void)changed;
#endif
}

void printRoster() {
    Serial.println("[roster] node  state     batt  rssi  age   position");
    bool any = false;
    for (uint8_t i = 1; i < ROSTER_MAX; i++) {
        NodeState& n = roster[i];
        if (!n.valid) continue;
        any = true;
        Serial.printf("[roster] 0x%02X  %-8s  %3u%%  %4d  %3lus  %.6f, %.6f\n",
                      i, n.sos ? "SOS" : (n.outOfPath ? "OUT_PATH" : "IN_PATH"),
                      n.battery, n.rssi, (unsigned long)((millis() - n.lastSeenMs) / 1000),
                      n.lat, n.lon);
    }
    if (!any) Serial.println("[roster] (nothing heard yet)");
}

#if GUIDE_HW
void tftText(const char* s, int x, int y, uint8_t size, uint16_t fg, uint16_t bg) {
    gfx->setTextSize(size);
    gfx->setTextColor(fg, bg);
    gfx->setCursor(x, y);
    gfx->print(s);
}

void tftRight(const char* s, int rx, int y, uint8_t size, uint16_t fg, uint16_t bg) {
    int16_t x1, y1;
    uint16_t w, h;
    gfx->setTextSize(size);
    gfx->getTextBounds(s, 0, 0, &x1, &y1, &w, &h);
    tftText(s, rx - w, y, size, fg, bg);
}

bool initGuideSd() {
    SD_MMC.setPins(SD_CLK_PIN, SD_CMD_PIN, SD_D0_PIN);
    if (!SD_MMC.begin("/sdcard", true) || SD_MMC.cardType() == CARD_NONE) {
        Serial.println("[sd] mount FAILED (card FAT32? seated?)");
        return false;
    }
    Serial.printf("[sd] mounted, %llu MB\n", SD_MMC.cardSize() / (1024ULL * 1024ULL));
    if (!SD_MMC.exists(LOG_PATH)) {
        File f = SD_MMC.open(LOG_PATH, FILE_WRITE);
        if (f) {
            f.println("ms,event,srcId,seq,lat,lon,pathState,batt,rssi");
            f.close();
        }
    }
    return true;
}

// One CSV row per mesh event. This file is what the phone pulls over BLE.
void logEvent(const char* event, uint8_t srcId, uint16_t seq,
              double lat, double lon, const char* pathState, uint8_t batt, int8_t rssi) {
    if (!sdReady) return;
    File f = SD_MMC.open(LOG_PATH, FILE_APPEND);
    if (!f) return;
    char line[128];
    snprintf(line, sizeof(line), "%lu,%s,%u,%u,%.6f,%.6f,%s,%u,%d",
             (unsigned long)millis(), event, srcId, seq, lat, lon, pathState, batt, rssi);
    f.println(line);
    f.close();
    loggedRows++;
}

void drawRowSlot(int slot, const RowSnapshot& s) {
    int w = gfx->width();
    int y = ROW_Y0 + slot * ROW_H;
    char buf[40];

    if (!s.used) {
        gfx->fillRect(0, y, w, ROW_H, C_BLACK);
        return;
    }

    uint16_t bg = C_BLACK, fg = C_GREEN;
    const char* state = "IN_PATH";
    if (s.outOfPath) { fg = C_ORANGE; state = "OUT_PATH"; }
    if (s.sos) { state = "SOS"; fg = C_WHITE; bg = s.flashOn ? C_RED : C_MAROON; }
    if (s.stale && !s.sos) { fg = C_LGREY; state = "no signal"; }

    gfx->fillRect(0, y, w, ROW_H - 2, bg);
    gfx->drawFastHLine(0, y + ROW_H - 1, w, C_DGREY);

    snprintf(buf, sizeof(buf), "%02X", s.id);
    tftText(buf, 8, y + 4, 3, s.id == myId ? C_YELLOW : fg, bg);
    tftText(state, 8, y + 30, 1, fg, bg);

    snprintf(buf, sizeof(buf), "%.5f", s.lat6 / 1e6);
    tftText(buf, 60, y + 4, 1, C_LGREY, bg);
    snprintf(buf, sizeof(buf), "%.5f", s.lon6 / 1e6);
    tftText(buf, 60, y + 16, 1, C_LGREY, bg);
    snprintf(buf, sizeof(buf), "%lus ago  %ddBm ", (unsigned long)s.ageS, s.rssi);
    tftText(buf, 60, y + 30, 1, s.stale ? C_ORANGE : C_LGREY, bg);

    int barX = w - 74;
    uint16_t barC = s.battery > 50 ? C_GREEN : (s.battery > 25 ? C_YELLOW : C_RED);
    gfx->drawRect(barX, y + 8, 66, 16, C_WHITE);
    gfx->fillRect(barX + 2, y + 10, (62 * s.battery) / 100, 12, barC);
    gfx->fillRect(barX + 2 + (62 * s.battery) / 100, y + 10, 62 - (62 * s.battery) / 100, 12, bg);
    snprintf(buf, sizeof(buf), "%u%% ", s.battery);
    tftText(buf, barX + 20, y + 28, 1, C_WHITE, bg);
}

void tickDisplay() {
    uint32_t now = millis();
    int w = gfx->width();

    if (!screenPainted) {
        gfx->fillScreen(C_BLACK);
        screenPainted = true;
        headerCache[0] = subHeaderCache[0] = '\0';
        for (int i = 0; i < MAX_ROWS; i++) rowCache[i] = RowSnapshot();
    }

    char header[64];
    snprintf(header, sizeof(header), "%s|%lu", trails::byIndex(trailIndex).name,
             (unsigned long)(now / 1000));
    if (strcmp(header, headerCache) != 0) {
        strncpy(headerCache, header, sizeof(headerCache) - 1);
        uint16_t hb = trekRunning ? C_NAVY : C_DGREY;
        gfx->fillRect(0, 0, w, 26, hb);
        tftText(trails::byIndex(trailIndex).name, 6, 5, 2, C_WHITE, hb);
        char buf[24];
        snprintf(buf, sizeof(buf), "%lus", (unsigned long)(now / 1000));
        tftRight(buf, w - 6, 6, 2, C_WHITE, hb);
    }

    char sub[64];
    snprintf(sub, sizeof(sub), "%s  poll %lus  SD %s  %lu rows",
             trekRunning ? "TREK" : "IDLE", (unsigned long)(pollIntervalMs / 1000),
             sdReady ? "ok" : "--", (unsigned long)loggedRows);
    if (strcmp(sub, subHeaderCache) != 0) {
        strncpy(subHeaderCache, sub, sizeof(subHeaderCache) - 1);
        gfx->fillRect(0, 28, w, 12, C_BLACK);
        tftText(sub, 6, 30, 1, C_LGREY, C_BLACK);
    }

    bool flashOn = (now / 400) % 2;
    int slot = 0;
    for (uint8_t i = 1; i < ROSTER_MAX && slot < MAX_ROWS; i++) {
        NodeState& n = roster[i];
        if (!n.valid) continue;

        RowSnapshot s;
        s.used = true;
        s.id = i;
        s.ageS = (now - n.lastSeenMs) / 1000;
        s.stale = s.ageS > 30;
        s.outOfPath = n.outOfPath;
        s.sos = n.sos;
        s.flashOn = n.sos ? flashOn : false;
        s.battery = n.battery;
        s.lat6 = (int32_t)llround(n.lat * 1e6);
        s.lon6 = (int32_t)llround(n.lon * 1e6);
        s.rssi = n.rssi;

        if (!s.sameAs(rowCache[slot])) {
            rowCache[slot] = s;
            drawRowSlot(slot, s);
        }
        slot++;
    }

    for (; slot < MAX_ROWS; slot++) {
        if (rowCache[slot].used) {
            rowCache[slot] = RowSnapshot();
            drawRowSlot(slot, rowCache[slot]);
        }
    }

    screenDirty = false;
    lastScreenMs = now;
}
#endif // GUIDE_HW

void printStatusPayload(const Frame& f) {
    if (f.payloadLen < 14) return;
    int32_t lat, lon;
    uint32_t ts;
    memcpy(&lat, f.payload, 4);
    memcpy(&lon, f.payload + 4, 4);
    memcpy(&ts, f.payload + 10, 4);
    Serial.printf("     pos %.6f, %.6f  %s  batt %u%%  t=%lus\n",
                  lat / 1e6, lon / 1e6,
                  f.payload[8] ? "OUT_PATH" : "IN_PATH",
                  f.payload[9], (unsigned long)ts);
}

void loadTrail(uint8_t index, bool announce) {
    trailIndex = index < trails::COUNT ? index : 0;
    const Trail& t = trails::byIndex(trailIndex);
    // Spread nodes along the trail so the roster does not show them stacked.
    double start = trailLengthMeters(t) * (0.1 * (myId % 5));
    walker.begin(t, start, 1.4, millis());
    corridor = CorridorTracker();
    wasOutOfPath = false;
    if (announce) {
        Serial.printf("[trail] %u '%s', %.0f m, starting at %.0f m\n",
                      trailIndex, t.name, trailLengthMeters(t), start);
    }
}

void setSosState(SosState s) {
    if (sosState == s) return;
    sosState = s;
    Serial.printf("[sos] %s\n", sosStateName(s));
    if (s == SosState::ACKED) sosAckedAt = millis();
}

void sendStatusToGuide();

void raiseSos() {
    uint8_t payload[16];
    sosIncidentActive = true;
    sosSeq = nextSeq;
    if (!originate(MsgType::SOS, BROADCAST_ID, 8, payload, buildSos(payload))) return;
    sosRetries = 0;
    sosNextRetryAt = millis() + SOS_RETRY_MS;
    setSosState(SosState::SENDING);
}

// Stands the incident down and tells the Guide straight away rather than
// leaving its roster showing an alert that is no longer real.
void standDownSos() {
    if (!sosIncidentActive && sosState == SosState::IDLE) return;
    sosIncidentActive = false;
    sosState = SosState::IDLE;
    sosRetries = 0;
    digitalWrite(SOS_LED_PIN, LOW);
    Serial.println("[sos] stood down, telling the Guide");
    if (myId != GUIDE_ID) sendStatusToGuide();
}

void applyConfig(const Frame& f) {
    if (f.payloadLen < 1) return;
    switch (static_cast<ConfigType>(f.payload[0])) {
        case ConfigType::SET_TRAIL:
            if (f.payloadLen >= 2) {
                loadTrail(f.payload[1], true);
                prefs.putUChar("trail", trailIndex);
            }
            break;
        case ConfigType::SET_DRIFT:
            if (f.payloadLen >= 3) {
                int16_t drift;
                memcpy(&drift, f.payload + 1, 2);
                walker.setDriftTarget(drift);
                Serial.printf("[drift] target set to %d m by the Guide\n", drift);
            }
            break;
        default:
            break;
    }
}

// Our own frame coming back from a neighbour is proof it is propagating.
// That is the only evidence a Trail Node has before the Guide answers.
void noteOwnFrameEcho(const Frame& f) {
    if (f.msgType != MsgType::SOS) return;
    if (sosState == SosState::SENDING) {
        Serial.println("     (heard a neighbour relay our SOS)");
        setSosState(SosState::RELAYED);
    }
}

void onPollReceived(const Frame& f) {
    stats.pollsHeard++;
    if (f.payloadLen >= 3) {
        memcpy(&lastPollGapS, f.payload + 1, 2);
        // A real Trail Node would deep-sleep for most of this window instead of
        // holding RX open. Here we only track it so a missed poll is visible.
        pollDueAt = millis() + (uint32_t)lastPollGapS * 1000;
        Serial.printf("     next poll in %us\n", lastPollGapS);
    }
    statusReplyAt = millis() + random(50, 300);
}

void onStatusReceived(const Frame& f) {
    if (myId != GUIDE_ID) return;
    uint8_t payload[8];
    originate(MsgType::ACK, f.srcId, 3, payload, buildAck(payload, f.srcId, f.seq));
}

void onAckReceived(const Frame& f) {
    if (f.payloadLen < 3) return;
    uint16_t ackedSeq;
    memcpy(&ackedSeq, f.payload + 1, 2);
    if (f.payload[0] != myId) return;
    if (awaitingStatusAck && ackedSeq == pendingStatusSeq) {
        awaitingStatusAck = false;
        stats.statusAcked++;
        Serial.println("     our STATUS was ACKed by the Guide");
    }
}

void onSosReceived(const Frame& f) {
    if (myId != GUIDE_ID) return;
    uint8_t payload[8];
    originate(MsgType::SOS_ACK, f.srcId, 8, payload, buildAck(payload, f.srcId, f.seq));
    Serial.printf("     *** SOS FROM NODE 0x%02X -- acknowledging ***\n", f.srcId);
#if GUIDE_HW
    logEvent("SOS_ACK", f.srcId, f.seq, 0.0, 0.0, "ACK", 0, 0);
#endif
}

void onSosAckReceived(const Frame& f) {
    if (f.payloadLen < 1 || f.payload[0] != myId) return;
    if (sosState == SosState::IDLE) return;
    setSosState(SosState::ACKED);
}

void handleRx(const RxItem& it) {
    uint8_t linkSrc = it.data[0];
    if (!linkAllowed(linkSrc)) {
        stats.filtered++;
        return;
    }

    Frame f;
    if (!Frame::decode(it.data + LINK_HDR, it.len - LINK_HDR, f)) {
        stats.malformed++;
        return;
    }

    if (f.srcId == myId) {
        noteOwnFrameEcho(f);
        return;
    }

    stats.rx++;
    Serial.printf("[rx] %-7s src=0x%02X dst=0x%02X seq=%u ttl=%u via=0x%02X rssi=%d dBm\n",
                  msgName(f.msgType), f.srcId, f.destId, f.seq, f.ttl, linkSrc, it.rssi);

    if (dedup.isDuplicate(f.srcId, f.seq, millis())) {
        stats.duplicates++;
        Serial.println("     duplicate -> dropped");
        return;
    }

    bool forMe = (f.destId == myId) || (f.destId == BROADCAST_ID);
    if (forMe) {
        stats.delivered++;
        Serial.println("     delivered to this node");
        if (myId == GUIDE_ID) rosterUpdate(f.srcId, f, it.rssi);

        switch (f.msgType) {
            case MsgType::POLL:    if (myId != GUIDE_ID) onPollReceived(f); break;
            case MsgType::STATUS:  printStatusPayload(f); onStatusReceived(f); break;
            case MsgType::ACK:     onAckReceived(f); break;
            case MsgType::SOS:     onSosReceived(f); break;
            case MsgType::SOS_ACK: onSosAckReceived(f); break;
            case MsgType::CONFIG:  applyConfig(f); break;
            default: break;
        }
    }

    bool relay = (f.destId != myId) && (f.ttl > 1);
    if (relay) {
        Frame r = f;
        r.ttl--;
        if (txQueue.push(r)) {
            stats.relayed++;
            scheduleJitter(f.msgType == MsgType::SOS);
            Serial.printf("     relaying with ttl=%u\n", r.ttl);
        } else {
            stats.queueDrops++;
            Serial.println("     relay DROPPED, tx queue full");
        }
    }
}

void pumpTx() {
    if ((int32_t)(millis() - nextTxAt) < 0) return;
    Frame f;
    if (!txQueue.pop(f)) return;

    if (sendFrame(f)) {
        stats.tx++;
        Serial.printf("[tx] %-7s src=0x%02X dst=0x%02X seq=%u ttl=%u\n",
                      msgName(f.msgType), f.srcId, f.destId, f.seq, f.ttl);
    } else {
        stats.txFail++;
        Serial.println("[tx] send failed");
    }
    nextTxAt = millis() + ((f.msgType == MsgType::SOS) ? 0 : random(50, 300));
}

void sendStatusToGuide() {
    uint8_t payload[16];
    pendingStatusSeq = nextSeq;
    if (originate(MsgType::STATUS, GUIDE_ID, 4, payload, buildStatus(payload))) {
        awaitingStatusAck = true;
    }
}

// Guide side of the cycle.
void tickPollScheduler() {
    if (myId != GUIDE_ID || !trekRunning) return;
    if ((int32_t)(millis() - nextPollAt) < 0) return;
    nextPollAt = millis() + pollIntervalMs;
    uint8_t payload[8];
    originate(MsgType::POLL, BROADCAST_ID, 4, payload, buildPoll(payload));
    stats.pollsSent++;
}

// Trail node side: answer a poll after the backoff, and notice a missed one.
void tickPollResponder() {
    if (myId == GUIDE_ID) return;

    if (statusReplyAt != 0 && (int32_t)(millis() - statusReplyAt) >= 0) {
        statusReplyAt = 0;
        sendStatusToGuide();
    }

    // Overdue by half an interval means we lost a poll. A sleeping node would
    // use this to decide to stay awake and resynchronise.
    if (pollDueAt != 0 && (int32_t)(millis() - (pollDueAt + lastPollGapS * 500UL)) >= 0) {
        pollDueAt = 0;
        stats.pollsMissed++;
        Serial.println("[poll] MISSED -- no POLL heard within the promised window");
    }
}

// Retransmit the SOS with a fresh sequence number until the Guide answers.
// A fresh number matters: reusing one would be suppressed by every relay's
// de-dup cache, so the retry would never reach a node that missed the first.
void tickSosRetry() {
    if (sosState != SosState::SENDING && sosState != SosState::RELAYED) return;
    if ((int32_t)(millis() - sosNextRetryAt) < 0) return;

    sosNextRetryAt = millis() + SOS_RETRY_MS;
    sosRetries++;
    uint8_t payload[16];
    sosSeq = nextSeq;
    originate(MsgType::SOS, BROADCAST_ID, 8, payload, buildSos(payload));
    Serial.printf("[sos] retry #%u, still %s\n", sosRetries,
                  sosState == SosState::RELAYED ? "unacknowledged" : "unconfirmed");
}

void tickSosLed() {
    uint32_t now = millis();
    bool on = false;
    switch (sosState) {
        case SosState::SENDING:
            on = (now / 100) % 2;
            break;
        case SosState::RELAYED: {
            uint32_t p = now % 1000;
            on = (p < 80) || (p >= 160 && p < 240);
            break;
        }
        case SosState::ACKED:
            on = true;
            // Stop the light after the hold, but leave the incident open on the
            // Guide until somebody actually stands it down.
            if (now - sosAckedAt > SOS_ACKED_HOLD_MS) sosState = SosState::IDLE;
            break;
        default:
            on = false;
            break;
    }
    digitalWrite(SOS_LED_PIN, on ? HIGH : LOW);
}

// Advances the simulated hiker and reports a corridor crossing the moment it happens,
// rather than waiting for the next poll.
void tickWalker() {
    uint32_t now = millis();
    if (now - lastWalkMs < WALK_TICK_MS) return;
    lastWalkMs = now;

    walker.update(now);

    if (!fixGate.isTrustworthy(walker.fixQuality())) return;

    bool out = corridor.update(walker.position(), trails::byIndex(trailIndex));
    if (out == wasOutOfPath) return;

    wasOutOfPath = out;
    Serial.printf("[corridor] %s  %.0f m from trail\n",
                  out ? "*** OUT_PATH ***" : "back IN_PATH", corridor.lastDistanceM());

    if (myId != GUIDE_ID) {
        sendStatusToGuide();
    } else {
        GeoPoint p = walker.position();
#if GUIDE_HW
        logEvent("CORRIDOR", myId, 0, p.lat, p.lon, out ? "OUT_PATH" : "IN_PATH", 92, 0);
#else
        (void)p;
#endif
    }
}

void printPosition() {
    GeoPoint p = walker.position();
    const Trail& t = trails::byIndex(trailIndex);
    GpsFixQuality q = walker.fixQuality();
    Serial.printf("[pos] %.6f, %.6f  on '%s'  %.0f/%.0f m along  drift %.0f->%.0f m\n",
                  p.lat, p.lon, t.name, walker.distanceAlongM(), trailLengthMeters(t),
                  walker.driftM(), walker.driftTargetM());
    Serial.printf("[pos] %s  %.0f m from trail  fix: %u sats hdop %.1f (%s)  %s\n",
                  corridor.isOutOfPath() ? "OUT_PATH" : "IN_PATH", corridor.lastDistanceM(),
                  q.satellites, q.hdop,
                  fixGate.isTrustworthy(q) ? "trusted" : "REJECTED, corridor frozen",
                  walker.paused() ? "paused" : "walking");
    Serial.printf("[pos] SOS: %s, incident %s\n", sosStateName(sosState),
                  sosIncidentActive ? "OPEN" : "none");
}

void printStats() {
    Serial.printf("[stats] node=0x%02X rx=%lu delivered=%lu dup=%lu relayed=%lu tx=%lu txFail=%lu\n",
                  myId, (unsigned long)stats.rx, (unsigned long)stats.delivered,
                  (unsigned long)stats.duplicates, (unsigned long)stats.relayed,
                  (unsigned long)stats.tx, (unsigned long)stats.txFail);
    Serial.printf("[stats] queueDrops=%lu filteredByTopology=%lu malformed=%lu queued=%u\n",
                  (unsigned long)stats.queueDrops, (unsigned long)stats.filtered,
                  (unsigned long)stats.malformed, (unsigned)txQueue.size());
    Serial.printf("[stats] pollsSent=%lu pollsHeard=%lu pollsMissed=%lu statusAcked=%lu\n",
                  (unsigned long)stats.pollsSent, (unsigned long)stats.pollsHeard,
                  (unsigned long)stats.pollsMissed, (unsigned long)stats.statusAcked);
}

void printConfig() {
    Serial.printf("[cfg] node id = 0x%02X%s, channel %u, seq starts at %u\n",
                  myId, myId == GUIDE_ID ? " (GUIDE)" : "", WIFI_CHANNEL, nextSeq);
    if (nbrAll) {
        Serial.println("[cfg] topology: hear everyone");
    } else {
        Serial.print("[cfg] topology: only hear nodes");
        for (uint8_t i = 0; i < nbrCount; i++) Serial.printf(" 0x%02X", nbrList[i]);
        Serial.println();
    }
    Serial.print("[cfg] trails:");
    for (size_t i = 0; i < trails::COUNT; i++) {
        Serial.printf(" %u=%s%s", (unsigned)i, trails::ALL[i].name, i == trailIndex ? "*" : "");
    }
    Serial.println();
    if (myId == GUIDE_ID) {
        Serial.printf("[cfg] trek %s, poll every %lus\n",
                      trekRunning ? "RUNNING" : "stopped", (unsigned long)(pollIntervalMs / 1000));
    }
}

void printHelp() {
    Serial.println("[help] id N        set this node's id (1 = Guide) and save");
    Serial.println("[help] trek start  Guide: broadcast the trail and begin polling  |  trek stop");
    Serial.println("[help] interval N  Guide: seconds between polls (default 15)");
    Serial.println("[help] roster      Guide: what every node last reported  |  clearsos");
    Serial.println("[help] log         Guide: dump the SD trek log  |  logclear");
    Serial.println("[help] trail N     load trail N here and broadcast it to every node");
    Serial.println("[help] drift M     walk this node M metres off the trail (0 returns to it)");
    Serial.println("[help] drift N M   tell node N to walk M metres off the trail");
    Serial.println("[help] speed M     walking speed in m/s   |  pause | resume | pos");
    Serial.println("[help] fix S H     fake S satellites and HDOP H (e.g. 'fix 3 9' to fail the gate)");
    Serial.println("[help] sos         raise an SOS, retried until the Guide ACKs  |  sosclear");
    Serial.println("[help] status      send STATUS to the Guide   |  poll   broadcast one POLL");
    Serial.println("[help] nbr all | nbr 2 3   fake a chain topology");
    Serial.println("[help] flood | flood full  queue STATUS then an SOS (priority check)");
    Serial.println("[help] stats | reset | cfg | help");
}

void handleCommand(char* line) {
    uint8_t payload[16];
    int a, b, c, d;
    float fa, fb;

    if (sscanf(line, "id %d", &a) == 1 && a >= 1 && a <= 254) {
        myId = (uint8_t)a;
        prefs.putUChar("id", myId);
        loadTrail(trailIndex, false);
        printConfig();
        // Announce straight away so the Guide lists the node now, rather than
        // leaving it invisible until the next poll comes round.
        if (myId != GUIDE_ID) statusReplyAt = millis() + 300;
    } else if (strcmp(line, "trek start") == 0) {
        if (myId != GUIDE_ID) {
            Serial.println("[trek] only the Guide (id 1) starts a trek");
        } else {
            trekRunning = true;
            nextPollAt = millis() + 500;
            payload[0] = static_cast<uint8_t>(ConfigType::SET_TRAIL);
            payload[1] = trailIndex;
            originate(MsgType::CONFIG, BROADCAST_ID, 4, payload, 2);
            Serial.printf("[trek] started on '%s', polling every %lus\n",
                          trails::byIndex(trailIndex).name, (unsigned long)(pollIntervalMs / 1000));
        }
    } else if (strcmp(line, "trek stop") == 0) {
        trekRunning = false;
        Serial.println("[trek] stopped");
    } else if (sscanf(line, "interval %d", &a) == 1 && a >= 2) {
        pollIntervalMs = (uint32_t)a * 1000;
        Serial.printf("[trek] polling every %ds\n", a);
    } else if (strcmp(line, "roster") == 0) {
        printRoster();
    } else if (strcmp(line, "clearsos") == 0) {
        for (uint8_t i = 1; i < ROSTER_MAX; i++) roster[i].sos = false;
        Serial.println("[roster] SOS flags cleared");
#if GUIDE_HW
        screenDirty = true;
    } else if (strcmp(line, "log") == 0) {
        if (!sdReady) { Serial.println("[sd] not ready"); return; }
        File f = SD_MMC.open(LOG_PATH, FILE_READ);
        if (!f) { Serial.println("[sd] no log yet"); return; }
        Serial.printf("[sd] %s, %u bytes, %lu rows this run\n", LOG_PATH, (unsigned)f.size(), (unsigned long)loggedRows);
        int n = 0;
        while (f.available() && n < 25) { Serial.printf("  %s\n", f.readStringUntil('\n').c_str()); n++; }
        if (f.available()) Serial.println("  ...(truncated)");
        f.close();
    } else if (strcmp(line, "logclear") == 0) {
        if (sdReady) {
            SD_MMC.remove(LOG_PATH);
            loggedRows = 0;
            initGuideSd();
            Serial.println("[sd] log reset");
        }
#endif
    } else if (strncmp(line, "nbr all", 7) == 0) {
        nbrAll = true;
        nbrCount = 0;
        prefs.putBool("nbrAll", true);
        printConfig();
    } else if (strncmp(line, "nbr", 3) == 0) {
        int n = sscanf(line, "nbr %d %d %d %d", &a, &b, &c, &d);
        int vals[4] = {a, b, c, d};
        nbrCount = 0;
        for (int i = 0; i < n && i < 4; i++) {
            if (vals[i] >= 1 && vals[i] <= 254) nbrList[nbrCount++] = (uint8_t)vals[i];
        }
        nbrAll = (nbrCount == 0);
        prefs.putBool("nbrAll", nbrAll);
        prefs.putBytes("nbr", nbrList, nbrCount);
        printConfig();
    } else if (sscanf(line, "trail %d", &a) == 1) {
        loadTrail((uint8_t)a, true);
        prefs.putUChar("trail", trailIndex);
        payload[0] = static_cast<uint8_t>(ConfigType::SET_TRAIL);
        payload[1] = trailIndex;
        originate(MsgType::CONFIG, BROADCAST_ID, 4, payload, 2);
    } else if (sscanf(line, "drift %d %d", &a, &b) == 2) {
        int16_t drift = (int16_t)b;
        payload[0] = static_cast<uint8_t>(ConfigType::SET_DRIFT);
        memcpy(payload + 1, &drift, 2);
        originate(MsgType::CONFIG, (uint8_t)a, 4, payload, 3);
        Serial.printf("[drift] told node 0x%02X to drift %d m\n", a, drift);
    } else if (sscanf(line, "drift %d", &a) == 1) {
        walker.setDriftTarget(a);
        Serial.printf("[drift] target %d m\n", a);
    } else if (sscanf(line, "speed %f", &fa) == 1) {
        walker.setSpeed(fa);
        Serial.printf("[walk] speed %.1f m/s\n", fa);
    } else if (sscanf(line, "fix %d %f", &a, &fb) == 2) {
        walker.setFixQuality((uint8_t)a, fb);
        printPosition();
    } else if (strcmp(line, "pause") == 0) {
        walker.setPaused(true);
        Serial.println("[walk] paused");
    } else if (strcmp(line, "resume") == 0) {
        walker.setPaused(false);
        Serial.println("[walk] walking");
    } else if (strcmp(line, "pos") == 0) {
        printPosition();
    } else if (strcmp(line, "sos") == 0) {
        raiseSos();
    } else if (strcmp(line, "sosclear") == 0) {
        standDownSos();
    } else if (strcmp(line, "status") == 0) {
        sendStatusToGuide();
    } else if (strcmp(line, "poll") == 0) {
        originate(MsgType::POLL, BROADCAST_ID, 4, payload, buildPoll(payload));
        stats.pollsSent++;
    } else if (strncmp(line, "flood", 5) == 0) {
        int count = strstr(line, "full") ? 40 : 15;
        int accepted = 0;
        for (int i = 0; i < count; i++) {
            if (originate(MsgType::STATUS, GUIDE_ID, 4, payload, buildStatus(payload))) accepted++;
        }
        Serial.printf("[flood] %d/%d STATUS queued, queue holds %u\n", accepted, count, (unsigned)txQueue.size());
        bool sosOk = originate(MsgType::SOS, BROADCAST_ID, 8, payload, buildSos(payload));
        Serial.printf("[flood] SOS %s. Watch the tx log: SOS should go out first.\n",
                      sosOk ? "ACCEPTED" : "REJECTED (queue full)");
    } else if (strcmp(line, "stats") == 0) {
        printStats();
    } else if (strcmp(line, "reset") == 0) {
        stats = Stats();
        Serial.println("[stats] cleared");
    } else if (strcmp(line, "cfg") == 0) {
        printConfig();
    } else if (strcmp(line, "help") == 0) {
        printHelp();
    } else if (line[0] != '\0') {
        Serial.println("[cmd] unknown, type help");
    }
}

void setup() {
    Serial.begin(115200);
    delay(500);
    Serial.println("\n[espnow-mesh] boot");

    pinMode(SOS_LED_PIN, OUTPUT);
    digitalWrite(SOS_LED_PIN, LOW);

    prefs.begin("mesh", false);
    myId = prefs.getUChar("id", 0);
    trailIndex = prefs.getUChar("trail", 0);
    nbrAll = prefs.getBool("nbrAll", true);
    nbrCount = prefs.getBytes("nbr", nbrList, sizeof(nbrList));
    if (nbrCount == 0) nbrAll = true;

    // Random start so a reboot does not replay sequence numbers that peers' de-dup caches still hold.
    nextSeq = (uint16_t)(esp_random() & 0xFFFF);

    rxQueue = xQueueCreate(16, sizeof(RxItem));

    WiFi.mode(WIFI_STA);
    WiFi.disconnect();
    esp_wifi_set_channel(WIFI_CHANNEL, WIFI_SECOND_CHAN_NONE);

    if (esp_now_init() != ESP_OK) {
        Serial.println("[espnow-mesh] esp_now_init FAILED");
        while (true) delay(1000);
    }
    esp_now_register_recv_cb(onEspNowRecv);

    esp_now_peer_info_t peer = {};
    memcpy(peer.peer_addr, BROADCAST_MAC, 6);
    peer.channel = WIFI_CHANNEL;
    peer.ifidx = WIFI_IF_STA;
    peer.encrypt = false;
    if (esp_now_add_peer(&peer) != ESP_OK) {
        Serial.println("[espnow-mesh] add broadcast peer FAILED");
        while (true) delay(1000);
    }

    loadTrail(trailIndex, true);

#if GUIDE_HW
    gfx->begin();
    gfx->invertDisplay(true);
    gfx->setRotation(1);
    gfx->fillScreen(C_BLACK);
    tftText("Guide Node", 6, 90, 3, C_WHITE, C_BLACK);
    tftText("starting mesh...", 6, 120, 1, C_LGREY, C_BLACK);
    sdReady = initGuideSd();
    screenDirty = true;
#endif

    Serial.printf("[espnow-mesh] MAC %s\n", WiFi.macAddress().c_str());
    if (myId == 0) {
        Serial.println("[espnow-mesh] NO NODE ID SET. Type: id 1   (1 = Guide, 2/3/4 = Trail)");
    } else if (myId != GUIDE_ID) {
        statusReplyAt = millis() + 1000; // announce on boot
    }
    printConfig();
    printHelp();
}

void loop() {
    static char line[48];
    static uint8_t idx = 0;
    while (Serial.available()) {
        char ch = Serial.read();
        if (ch == '\r') continue;
        if (ch == '\n') {
            line[idx] = '\0';
            idx = 0;
            handleCommand(line);
        } else if (idx < sizeof(line) - 1) {
            line[idx++] = ch;
        }
    }

    RxItem item;
    while (xQueueReceive(rxQueue, &item, 0) == pdTRUE) {
        if (myId != 0) handleRx(item);
    }

    if (myId == 0) return;

    tickWalker();
    tickPollScheduler();
    tickPollResponder();
    tickSosRetry();
    tickSosLed();
    pumpTx();

    if (myId == GUIDE_ID) rosterUpdateSelf();
#if GUIDE_HW
    tickDisplay();
#endif
}
