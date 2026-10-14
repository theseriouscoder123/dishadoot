// DishaDoot Trail Node -- ESP32 DevKit-C (classic).
//
// Board settings (Tools menu): Board = "ESP32 Dev Module", defaults are fine.
// No display, no SD, no BLE -- this node only talks to the mesh.
//
// Wiring: the onboard LED (GPIO 2) shows SOS state, and a buzzer on GPIO 26
// sounds the same patterns for the hiker carrying the node -- the leader's
// phone is no help to the person who has walked off the path.
//
// SOS button: a bare tactile switch between GPIO 4 and GND, nothing else needed.
// GPIO 4 has an internal pull-up; the draft pin map's GPIO 34 is input-only with no
// pull-up and would need an external resistor.
//   press -> raise SOS      press twice within 1 s -> stand it down
//
// Set the node id once over serial, saved to flash: "id 2", "id 3", "id 4".
//
// Position: the SimulatedWalker by default, a real NEO-6M only when asked for.
// Fit a jumper between GPIO 13 and GND to enable the GPS; with nothing fitted
// the node walks the simulator exactly as it always has. The demo is indoors,
// where no module can get a fix, so the safe state is the default state and
// nothing on the bench can wander into real GPS by accident.
//   GPS TX -> GPIO16, GPS RX -> GPIO17, VCC -> 3V3, GND -> GND.
// Even with the jumper fitted the node keeps walking the simulator until the
// GPS has a fix that passes FixQualityGate, and falls back if the fix goes
// stale -- so a knocked-on jumper indoors cannot strand a node with no
// position. `pos` says which source is being believed.

#include <Arduino.h>
#include <WiFi.h>
#include <esp_now.h>
#include <esp_wifi.h>
#include <esp_random.h>
#include <Preferences.h>
#include <TinyGPSPlus.h>
#include <math.h>

#include "frame.h"
#include "dedup.h"
#include "priority_queue.h"
#include "corridor.h"
#include "trails.h"
#include "trail_codec.h"
#include "sim_walker.h"
#include "gps_gate.h"

using namespace mesh;

// ---------------------------------------------------------------- config

constexpr uint8_t WIFI_CHANNEL = 1;
constexpr uint8_t GUIDE_ID = 0x01;
constexpr size_t LINK_HDR = 1;
constexpr size_t MAX_WIRE = LINK_HDR + MAX_FRAME_LEN;
constexpr uint32_t WALK_TICK_MS = 200;
constexpr uint32_t SOS_RETRY_MS = 10000;      // demo pace; the field value is ~30 s
constexpr uint32_t SOS_ACKED_HOLD_MS = 6000;
constexpr int SOS_LED_PIN = 2;
// Buzzer (KY-012 or any active/passive piezo) between this pin and GND. With
// nothing wired, the pin just toggles and the node behaves exactly as before.
constexpr int BUZZER_PIN = 26;
constexpr int SOS_BUTTON_PIN = 4;
// Real GPS is opt-in on a jumper rather than a serial command: a jumper
// survives a power cycle and needs no laptop at the trailhead. Active LOW with
// the internal pull-up, so an empty header reads "off" -- a bare signal input
// would float, and a floating pin is exactly what produced the garbage NMEA
// during bring-up. GPIO 13 is clear of the draft LoRa pin map (which claims 27
// for DIO1), so fitting the radio later does not fight this jumper.
constexpr int GPS_ENABLE_PIN = 13;
constexpr int GPS_RX_PIN = 16; // the module's TX lands here
constexpr int GPS_TX_PIN = 17;
constexpr uint32_t GPS_BAUD = 9600;
constexpr uint32_t GPS_ENABLE_DEBOUNCE_MS = 250;
// No trusted fix for this long and the node goes back to the simulator rather
// than reporting a position it no longer believes.
constexpr uint32_t GPS_STALE_MS = 5000;
constexpr uint32_t BTN_DEBOUNCE_MS = 40;
constexpr uint32_t BTN_MULTI_PRESS_MS = 1000;
const uint8_t BROADCAST_MAC[6] = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};

constexpr uint8_t PATH_OUT_BIT = 0x01;
constexpr uint8_t PATH_SOS_BIT = 0x02;
// The leader has said, in as many words, that help is on the way.
constexpr uint8_t PATH_HELP_BIT = 0x04;

// ---------------------------------------------------------------- state

struct RxItem {
    uint8_t data[MAX_WIRE];
    uint8_t len;
    int8_t rssi;
};

struct Stats {
    uint32_t rx = 0, delivered = 0, duplicates = 0, relayed = 0;
    uint32_t tx = 0, txFail = 0, queueDrops = 0, filtered = 0, malformed = 0;
    uint32_t pollsHeard = 0, pollsMissed = 0, statusAcked = 0;
};

// What the person who pressed the button can tell from the LED.
enum class SosState : uint8_t {
    IDLE,      // off
    SENDING,   // fast blink: transmitted, nothing heard back yet
    RELAYED,   // double pulse: a neighbour rebroadcast it, so it is moving
    ACKED,     // solid: the Guide confirmed it
    HELP,      // heartbeat: a person read it and said help is coming
};

QueueHandle_t rxQueue;
Preferences prefs;
DedupCache dedup;
PriorityQueue txQueue;
Stats stats;

SimulatedWalker walker;
CorridorTracker corridor;
FixQualityGate fixGate;

// The real GPS, idle unless the jumper is fitted. The UART is not even started
// until then, so a miswired module cannot spam the node during a demo.
HardwareSerial gpsSerial(2);
TinyGPSPlus gps;
bool gpsEnabled = false; // the jumper
bool gpsLive = false;    // ...and a trusted fix that has not gone stale
GeoPoint gpsPos{0.0, 0.0};
GpsFixQuality gpsQuality{0, 99.9};
uint32_t lastTrustedFixMs = 0;

// One place decides which source is believed, so STATUS, SOS and the corridor
// can never disagree about where this node is.
GeoPoint positionNow() { return gpsLive ? gpsPos : walker.position(); }
GpsFixQuality fixQualityNow() { return gpsLive ? gpsQuality : walker.fixQuality(); }
uint8_t trailIndex = 0;
bool wasOutOfPath = false;
uint32_t lastWalkMs = 0;

// Held outside the walker because loading a trail rebuilds it from scratch.
// Without this, starting a trek silently threw away the speed the leader had
// just set, which looks exactly like the speed command not working at all.
float walkSpeedMps = 1.4f;

// Whether the Guide says a trek is under way, learned from every POLL. Until
// it is, the hiker stands at the trailhead: walking only starts when the
// leader starts the trek, and that is most of what "start" means to a node.
bool trekLive = false;

// The leader paused the trek (POLL flags bit1): everyone stands still where
// they are until it resumes. SOS and reporting carry on as normal.
bool trekPaused = false;

bool shouldWalk() { return trekLive && !trekPaused; }

// Number of the trek this node last set off on, also from the POLL. A new
// number means a new trek: back to the trailhead first. Keyed on the number
// rather than on the one SET_TRAIL broadcast at the start, so a node that
// missed that frame -- or finished the last trek at the far end -- still
// lines up and walks instead of standing where the last trek left it.
uint16_t seenTrekNo = 0;

// Metres between hikers at the trailhead, so they do not start stacked on one
// point.
constexpr double TRAILHEAD_SPACING_M = 5.0;

// A trail pushed from the phone through the Guide. Kept in flash, so a node
// that reboots mid-trek comes back checking the same path it left.
TrailAssembler trailAsm;
PackedTrail uploadedPacked;
GeoPoint uploadedPts[MAX_TRAIL_POINTS];
Trail uploadedTrail{"Uploaded", uploadedPts, 0};
bool haveUploaded = false;

// CRC id of the trail this node is judging "off trail" against, carried in
// every STATUS. Compiled trails get one from the same encoding, so the Guide
// compares like with like and can see a node that disagrees with the group.
uint32_t currentTrailId = 0;

const Trail& activeTrail() {
    if (trailIndex == UPLOADED_TRAIL_INDEX && haveUploaded) return uploadedTrail;
    return trails::byIndex(trailIndex);
}

uint8_t myId = 0;
uint16_t nextSeq = 0;
uint32_t nextTxAt = 0;

// Fake a chain topology on a desk: only accept frames from these neighbours.
// The link header carrying the last transmitter is a test-only byte; a real LoRa
// link has no such field and this goes away with it.
bool nbrAll = true;
uint8_t nbrList[8];
uint8_t nbrCount = 0;

uint32_t statusReplyAt = 0;
uint32_t pollDueAt = 0;
uint16_t lastPollGapS = 0;
uint16_t pendingStatusSeq = 0;
bool awaitingStatusAck = false;

SosState sosState = SosState::IDLE;
uint16_t sosSeq = 0;
uint8_t sosRetries = 0;
uint32_t sosNextRetryAt = 0;
uint32_t sosAckedAt = 0;

// The incident outlives the LED: being told "we heard you" is not the same as no
// longer needing help, so this stays set until someone stands it down. Every STATUS
// carries it, which is how the Guide's roster clears itself.
bool sosIncidentActive = false;

// The leader pressed "Help is on the way". A radio acknowledgement only says
// the message arrived; this says somebody read it and is acting, which is the
// thing the person holding the button actually wants to know. It outlives the
// LED hold and is carried in every STATUS, so the app can show it too.
bool helpComing = false;

// The buzzer can be turned off from serial for a quiet room; the LED never is.
bool buzzerEnabled = true;

void sendStatusToGuide();

// ---------------------------------------------------------------- helpers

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
        case SosState::HELP: return "HELP IS ON THE WAY";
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

    // Register our own frame so a neighbour relaying it back reads as a duplicate.
    dedup.isDuplicate(myId, f.seq, millis());

    if (!txQueue.push(f)) {
        stats.queueDrops++;
        Serial.printf("[tx] QUEUE FULL: %s seq=%u was NOT queued\n", msgName(t), f.seq);
        return false;
    }
    scheduleJitter(t == MsgType::SOS);
    return true;
}

// STATUS payload, 20 bytes: lat, lon (x1e6), pathState, battery, timestamp,
// trailId, speed (tenths of m/s), walk flags.
// pathState is a bitfield: bit0 = off the corridor, bit1 = SOS incident open.
// Walk flags: bit0 = walking, bit1 = reached the end of the trail.
// Speed is reported rather than trusted to arrive: the Guide compares it with
// the speed the leader asked for and resends until the two agree.
uint8_t buildStatus(uint8_t* out) {
    GeoPoint p = positionNow();
    int32_t lat = (int32_t)llround(p.lat * 1e6);
    int32_t lon = (int32_t)llround(p.lon * 1e6);
    uint32_t ts = millis() / 1000;
    memcpy(out, &lat, 4);
    memcpy(out + 4, &lon, 4);
    out[8] = (corridor.isOutOfPath() ? PATH_OUT_BIT : 0) |
             (sosIncidentActive ? PATH_SOS_BIT : 0) | (helpComing ? PATH_HELP_BIT : 0);
    out[9] = 87;
    memcpy(out + 10, &ts, 4);
    memcpy(out + 14, &currentTrailId, 4);
    float tenths = walkSpeedMps * 10.0f + 0.5f;
    out[18] = tenths > 255.0f ? 255 : (uint8_t)tenths;
    // On real GPS the walk flags come from a hiker, not a simulator: they are
    // walking, and "arrived" is not something this node can yet tell from a
    // real fix, so it is not claimed.
    bool arrived = !gpsLive && walker.arrived();
    out[19] = gpsLive ? 0x01
                      : ((walker.paused() || arrived ? 0 : 0x01) | (arrived ? 0x02 : 0));
    return 20;
}

uint8_t buildSos(uint8_t* out) {
    GeoPoint p = positionNow();
    int32_t lat = (int32_t)llround(p.lat * 1e6);
    int32_t lon = (int32_t)llround(p.lon * 1e6);
    memcpy(out, &lat, 4);
    memcpy(out + 4, &lon, 4);
    out[8] = 1;
    return 9;
}

void loadTrail(uint8_t index, bool announce) {
    if (index == UPLOADED_TRAIL_INDEX) {
        // Asked for the uploaded trail before it has arrived: stay on the
        // current one. The STATUS still carries the old id, so the Guide keeps
        // the carousel running until this node catches up.
        if (!haveUploaded) {
            Serial.println("[trail] uploaded trail not received yet, keeping the current one");
            return;
        }
        trailIndex = UPLOADED_TRAIL_INDEX;
        currentTrailId = uploadedPacked.id();
    } else {
        trailIndex = index < trails::COUNT ? index : 0;
        static PackedTrail scratch; // 800+ bytes: kept off the stack
        currentTrailId = packTrail(trails::byIndex(trailIndex), scratch) ? scratch.id() : 0;
    }

    const Trail& t = activeTrail();
    // Everyone starts at the trailhead, a few metres apart, and stays there
    // until the trek starts.
    double start = TRAILHEAD_SPACING_M * (myId > 1 ? myId - 1 : 0);
    walker.begin(t, start, walkSpeedMps, millis());
    walker.setPingPong(false); // a hiker who reaches the end has arrived
    walker.setPaused(!shouldWalk());
    corridor = CorridorTracker();
    wasOutOfPath = false;
    if (announce) {
        Serial.printf("[trail] '%s' id %08lX, %u points, %.0f m, starting at %.0f m\n",
                      t.name, (unsigned long)currentTrailId, (unsigned)t.count,
                      trailLengthMeters(t), start);
    }
}

// Takes a trail the assembler has verified, keeps it in flash, and switches
// to it. Only ever called with a trail whose CRC matched its id.
void adoptUploadedTrail(const PackedTrail& p) {
    uploadedPacked = p;
    uploadedTrail.count = uploadedPacked.unpack(uploadedPts, MAX_TRAIL_POINTS);
    haveUploaded = true;

    // The id is stored beside the points so a corrupted flash read on boot is
    // caught by recomputing it, rather than walked as a trail.
    prefs.putBytes("utrail", &uploadedPacked, sizeof(uploadedPacked));
    prefs.putUInt("utrailId", uploadedPacked.id());

    loadTrail(UPLOADED_TRAIL_INDEX, true);
    prefs.putUChar("trail", trailIndex);
    sendStatusToGuide(); // tell the Guide now, not at the next poll
}

void restoreUploadedTrail() {
    size_t n = prefs.getBytes("utrail", &uploadedPacked, sizeof(uploadedPacked));
    if (n != sizeof(uploadedPacked)) return;
    if (uploadedPacked.count < 2 || uploadedPacked.count > MAX_TRAIL_POINTS ||
        uploadedPacked.id() != prefs.getUInt("utrailId", 0)) {
        Serial.println("[trail] stored upload failed its CRC check, ignoring it");
        return;
    }
    uploadedTrail.count = uploadedPacked.unpack(uploadedPts, MAX_TRAIL_POINTS);
    haveUploaded = true;
    Serial.printf("[trail] uploaded trail %08lX restored from flash\n",
                  (unsigned long)uploadedPacked.id());
}

// ---------------------------------------------------------------- SOS

void setSosState(SosState s) {
    if (sosState == s) return;
    sosState = s;
    Serial.printf("[sos] %s\n", sosStateName(s));
    if (s == SosState::ACKED) sosAckedAt = millis();
}

void raiseSos() {
    uint8_t payload[16];
    sosIncidentActive = true;
    sosSeq = nextSeq;
    if (!originate(MsgType::SOS, BROADCAST_ID, 8, payload, buildSos(payload))) return;
    sosRetries = 0;
    sosNextRetryAt = millis() + SOS_RETRY_MS;
    setSosState(SosState::SENDING);
}

// Stands the incident down and tells the Guide straight away, rather than leaving
// its roster showing an alert that is no longer real.
void standDownSos() {
    if (!sosIncidentActive && sosState == SosState::IDLE) return;
    sosIncidentActive = false;
    sosState = SosState::IDLE;
    sosRetries = 0;
    helpComing = false;
    digitalWrite(SOS_LED_PIN, LOW);
    noTone(BUZZER_PIN);
    Serial.println("[sos] stood down, telling the Guide");
    sendStatusToGuide();
}

// Retransmit with a fresh sequence number until the Guide answers. A fresh number
// matters: reusing one would be suppressed by every relay's de-dup cache, so the
// retry could never reach a node that missed the first copy.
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

// Acts on debounced press edges only, never on how long the button is held --
// contact bounce during a hold was resetting the timer and losing the gesture.
//
// Idle        : one press raises an SOS, immediately. An emergency control must
//               never wait to find out whether a second press is coming.
// SOS open    : two presses within a second stand it down. Deliberate enough that
//               a knock against a rucksack strap cannot cancel a live alert.
void tickSosButton() {
    static int lastRaw = HIGH;
    static int stable = HIGH;
    static uint32_t lastEdgeMs = 0;
    static uint8_t pressCount = 0;
    static uint32_t firstPressMs = 0;

    int raw = digitalRead(SOS_BUTTON_PIN);
    uint32_t now = millis();

    if (raw != lastRaw) {
        lastRaw = raw;
        lastEdgeMs = now;
        return; // let it settle
    }
    if (now - lastEdgeMs < BTN_DEBOUNCE_MS) return;

    if (raw == stable) {
        if (pressCount > 0 && now - firstPressMs > BTN_MULTI_PRESS_MS) {
            pressCount = 0;
            Serial.println("[btn] stand-down cancelled, SOS still open");
        }
        return;
    }

    stable = raw;
    if (stable == HIGH) return; // act on the press, not the release

    if (!sosIncidentActive) {
        Serial.println("[btn] press -> SOS");
        raiseSos();
        pressCount = 0;
        return;
    }

    if (pressCount == 0) {
        pressCount = 1;
        firstPressMs = now;
        Serial.println("[btn] press again within 1s to stand the SOS down");
    } else {
        pressCount = 0;
        Serial.println("[btn] double press -> standing SOS down");
        standDownSos();
    }
}

// The hiker's own warnings. The leader's phone is no use to the person who
// walked off the path: they need to hear it themselves.
//
//   SOS unconfirmed : urgent triple chirp every 2 s
//   help is coming  : two soft beats every 4 s, matching the LED
//   off the trail   : two short beeps every 6 s, until they are back
void tickBuzzer() {
    static bool sounding = false;
    static uint32_t startedAt = 0;
    static uint8_t lastPattern = 0;

    uint8_t pattern = 0; // 0 none, 1 SOS, 2 help, 3 off trail
    if (sosState == SosState::SENDING || sosState == SosState::RELAYED) {
        pattern = 1;
    } else if (helpComing && sosIncidentActive) {
        pattern = 2;
    } else if (corridor.isOutOfPath()) {
        pattern = 3;
    }

    if (!buzzerEnabled || pattern == 0) {
        if (sounding) {
            noTone(BUZZER_PIN);
            sounding = false;
        }
        lastPattern = pattern;
        return;
    }

    uint32_t now = millis();
    if (pattern != lastPattern) {
        lastPattern = pattern;
        startedAt = now;
    }
    uint32_t cycle = pattern == 1 ? 2000 : (pattern == 2 ? 4000 : 6000);
    uint32_t t = (now - startedAt) % cycle;

    bool want = false;
    uint16_t freq = 2000;
    switch (pattern) {
        case 1: // chirp, chirp, chirp
            want = (t < 90) || (t >= 180 && t < 270) || (t >= 360 && t < 450);
            freq = 2700;
            break;
        case 2: // the heartbeat, in sound
            want = (t < 180) || (t >= 360 && t < 540);
            freq = 1400;
            break;
        default: // two short beeps, lower and less alarming
            want = (t < 120) || (t >= 260 && t < 380);
            freq = 1900;
            break;
    }

    if (want && !sounding) {
        tone(BUZZER_PIN, freq);
        sounding = true;
    } else if (!want && sounding) {
        noTone(BUZZER_PIN);
        sounding = false;
    }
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
        case SosState::HELP: {
            // A slow heartbeat, two beats a cycle: unmistakably different from
            // the "sending" flicker, and it keeps going. Somebody sitting with
            // a broken ankle should be able to look down at any moment and see
            // that they were heard.
            uint32_t p = now % 2000;
            on = (p < 220) || (p >= 400 && p < 620);
            break;
        }
        default:
            on = false;
            break;
    }
    digitalWrite(SOS_LED_PIN, on ? HIGH : LOW);
}

// ---------------------------------------------------------------- protocol

void sendStatusToGuide() {
    uint8_t payload[20];
    pendingStatusSeq = nextSeq;
    if (originate(MsgType::STATUS, GUIDE_ID, 4, payload, buildStatus(payload))) {
        awaitingStatusAck = true;
    }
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
        case ConfigType::HELP_COMING:
            if (f.payloadLen >= 2) {
                bool coming = f.payload[1] != 0;
                if (coming != helpComing) {
                    helpComing = coming;
                    Serial.println(coming ? "[sos] the leader says HELP IS ON THE WAY"
                                          : "[sos] the leader withdrew the help message");
                    if (coming && sosIncidentActive) setSosState(SosState::HELP);
                    sendStatusToGuide(); // confirm it, so the app can show it
                }
            }
            break;
        case ConfigType::SET_SPEED:
            if (f.payloadLen >= 2) {
                walkSpeedMps = f.payload[1] / 10.0f;
                walker.setSpeed(walkSpeedMps);
                Serial.printf("[walk] speed set to %.1f m/s by the Guide\n", walkSpeedMps);
                // Confirm it now rather than at the next poll, so the leader
                // sees the new speed land within a second.
                if (statusReplyAt == 0) statusReplyAt = millis() + random(50, 400);
            }
            break;
        case ConfigType::TRAIL_BEGIN:
            if (f.payloadLen >= 15) {
                uint32_t id;
                uint16_t count;
                int32_t lat7, lon7;
                memcpy(&id, f.payload + 1, 4);
                memcpy(&count, f.payload + 5, 2);
                memcpy(&lat7, f.payload + 7, 4);
                memcpy(&lon7, f.payload + 11, 4);
                if (id == currentTrailId) break; // already on it
                if (haveUploaded && uploadedPacked.id() == id) {
                    // Held it from before (flash), just not using it: no need
                    // to receive a single chunk.
                    loadTrail(UPLOADED_TRAIL_INDEX, true);
                    prefs.putUChar("trail", trailIndex);
                    sendStatusToGuide();
                    break;
                }
                if (!trailAsm.active() || trailAsm.id() != id) {
                    Serial.printf("[trail] receiving %08lX, %u points\n", (unsigned long)id, count);
                }
                trailAsm.begin(id, count, lat7, lon7);
            }
            break;
        case ConfigType::TRAIL_CHUNK:
            if (f.payloadLen >= 8) {
                uint32_t id;
                uint16_t start;
                memcpy(&id, f.payload + 1, 4);
                memcpy(&start, f.payload + 5, 2);
                uint8_t n = f.payload[7];
                if (8 + n * 4 > f.payloadLen) break;
                if (!trailAsm.addPoints(id, start, n, f.payload + 8)) break;
                if (trailAsm.verified()) {
                    Serial.printf("[trail] %08lX complete and verified\n", (unsigned long)id);
                    adoptUploadedTrail(trailAsm.trail());
                    trailAsm.reset();
                } else if (trailAsm.complete()) {
                    // Every point is here but the CRC disagrees: something was
                    // corrupted in flight. Not adopted, and not discarded
                    // either -- the next carousel pass resends every chunk and
                    // overwrites the bad point, and it verifies then.
                    static uint32_t warnedFor = 0;
                    if (warnedFor != id) {
                        warnedFor = id;
                        Serial.println("[trail] all points in but CRC mismatch, waiting for the next pass");
                    }
                }
            }
            break;
        default:
            break;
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
    // Byte 3: trek flags from the Guide. Older Guide firmware sends 3 bytes and
    // no flag, in which case the node keeps walking as it always did.
    // Bit 1 of the flags: the trek is paused.
    // Bytes 4-5: the trek number, so a node can tell a new trek from the one
    // it has already walked.
    bool live = f.payloadLen >= 4 ? (f.payload[3] & 0x01) != 0 : true;
    bool paused = f.payloadLen >= 4 && (f.payload[3] & 0x02) != 0;
    uint16_t trekNo = 0;
    if (f.payloadLen >= 6) memcpy(&trekNo, f.payload + 4, 2);
    bool wasLive = trekLive, wasPaused = trekPaused;
    trekLive = live;
    trekPaused = live && paused;
    if (live && trekNo != 0 && trekNo != seenTrekNo) {
        seenTrekNo = trekNo;
        loadTrail(trailIndex, false); // back to the trailhead, then walk
        Serial.printf("[trek] trek %u started: walking from the trailhead at %.1f m/s\n",
                      trekNo, walkSpeedMps);
    } else if (live != wasLive) {
        walker.setPaused(!shouldWalk());
        Serial.printf("[trek] %s\n", trekLive ? "started: walking from the trailhead"
                                             : "ended: stopping where I am");
    } else if (trekPaused != wasPaused) {
        walker.setPaused(!shouldWalk());
        Serial.printf("[trek] %s\n", trekPaused ? "paused: standing still"
                                               : "resumed: walking on");
    }
    statusReplyAt = millis() + random(50, 300);
}

void onAckReceived(const Frame& f) {
    if (f.payloadLen < 3 || f.payload[0] != myId) return;
    uint16_t ackedSeq;
    memcpy(&ackedSeq, f.payload + 1, 2);
    if (awaitingStatusAck && ackedSeq == pendingStatusSeq) {
        awaitingStatusAck = false;
        stats.statusAcked++;
        Serial.println("     our STATUS was ACKed by the Guide");
    }
}

void onSosAckReceived(const Frame& f) {
    if (f.payloadLen < 1 || f.payload[0] != myId) return;
    if (sosState == SosState::IDLE) return;
    setSosState(SosState::ACKED);
}

// Our own frame coming back from a neighbour is proof it is propagating. That is
// the only evidence this node has before the Guide answers.
void noteOwnFrameEcho(const Frame& f) {
    if (f.msgType != MsgType::SOS) return;
    if (sosState == SosState::SENDING) {
        Serial.println("     (heard a neighbour relay our SOS)");
        setSosState(SosState::RELAYED);
    }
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
        switch (f.msgType) {
            case MsgType::POLL:    onPollReceived(f); break;
            case MsgType::ACK:     onAckReceived(f); break;
            case MsgType::SOS_ACK: onSosAckReceived(f); break;
            case MsgType::CONFIG:  applyConfig(f); break;
            default: break;
        }
    }

    if (f.destId != myId && f.ttl > 1) {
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

void tickPollResponder() {
    if (statusReplyAt != 0 && (int32_t)(millis() - statusReplyAt) >= 0) {
        statusReplyAt = 0;
        sendStatusToGuide();
    }

    // Overdue by half an interval means we lost a poll. A sleeping node would use
    // this to decide to stay awake and resynchronise.
    if (pollDueAt != 0 && (int32_t)(millis() - (pollDueAt + lastPollGapS * 500UL)) >= 0) {
        pollDueAt = 0;
        stats.pollsMissed++;
        Serial.println("[poll] MISSED -- no POLL heard within the promised window");
    }
}

// Watches the enable jumper. Starting the UART only on demand means an
// unplugged or miswired module is silent rather than noisy.
void tickGpsEnable() {
    static int lastRaw = HIGH;
    static uint32_t lastEdgeMs = 0;

    int raw = digitalRead(GPS_ENABLE_PIN);
    uint32_t now = millis();
    if (raw != lastRaw) {
        lastRaw = raw;
        lastEdgeMs = now;
        return;
    }
    if (now - lastEdgeMs < GPS_ENABLE_DEBOUNCE_MS) return;

    bool want = (raw == LOW); // jumper to GND
    if (want == gpsEnabled) return;

    gpsEnabled = want;
    if (gpsEnabled) {
        gpsSerial.begin(GPS_BAUD, SERIAL_8N1, GPS_RX_PIN, GPS_TX_PIN);
        Serial.printf("[gps] enabled on GPIO%d/%d @ %lu -- walking the simulator "
                      "until a trusted fix arrives\n",
                      GPS_RX_PIN, GPS_TX_PIN, (unsigned long)GPS_BAUD);
    } else {
        gpsSerial.end();
        gpsLive = false;
        Serial.println("[gps] disabled, back on the simulator");
    }
}

// Reads the module and decides whether its fix is worth believing. The
// handover is deliberately one-way-at-a-time: trusted fixes take over, a stale
// fix hands straight back, and the node is never left without a position.
void tickGps() {
    if (!gpsEnabled) return;

    while (gpsSerial.available()) gps.encode(gpsSerial.read());

    uint32_t now = millis();
    // age() matters as much as isValid(): TinyGPS++ leaves a location valid
    // forever once it has seen one, so a module that stops talking would
    // otherwise pin this node to wherever it last was.
    if (gps.location.isValid() && gps.location.age() < GPS_STALE_MS &&
        gps.satellites.isValid() && gps.hdop.isValid()) {
        uint32_t sats = gps.satellites.value();
        GpsFixQuality q{(uint8_t)(sats > 255 ? 255 : sats), gps.hdop.hdop()};
        if (fixGate.isTrustworthy(q)) {
            gpsQuality = q;
            gpsPos = GeoPoint{gps.location.lat(), gps.location.lng()};
            lastTrustedFixMs = now;
            if (!gpsLive) {
                gpsLive = true;
                Serial.printf("[gps] LIVE -- %u sats, hdop %.1f, position is now real\n",
                              q.satellites, q.hdop);
            }
        }
    }

    if (gpsLive && now - lastTrustedFixMs > GPS_STALE_MS) {
        gpsLive = false;
        Serial.println("[gps] fix went stale, falling back to the simulator");
    }
}

// Advances the simulated hiker and reports a corridor crossing the moment it
// happens, rather than waiting for the next poll.
void tickWalker() {
    uint32_t now = millis();
    if (now - lastWalkMs < WALK_TICK_MS) return;
    lastWalkMs = now;

    // Frozen rather than paused while the GPS has the floor, so falling back
    // resumes the walk where it left off instead of at the trailhead.
    if (!gpsLive) walker.update(now);
    if (!fixGate.isTrustworthy(fixQualityNow())) return;

    bool out = corridor.update(positionNow(), activeTrail());
    if (out == wasOutOfPath) return;

    wasOutOfPath = out;
    Serial.printf("[corridor] %s  %.0f m from trail\n",
                  out ? "*** OUT_PATH ***" : "back IN_PATH", corridor.lastDistanceM());
    sendStatusToGuide();
}

// ---------------------------------------------------------------- serial

void printPosition() {
    GeoPoint p = positionNow();
    const Trail& t = activeTrail();
    GpsFixQuality q = fixQualityNow();
    Serial.printf("[pos] source: %s\n",
                  gpsLive ? "REAL GPS"
                          : (gpsEnabled ? "simulator (GPS enabled, waiting for a trusted fix)"
                                        : "simulator (GPS off -- jumper GPIO 13 to GND to enable)"));
    Serial.printf("[pos] %.6f, %.6f  on '%s'  %.0f/%.0f m along  drift %.0f->%.0f m\n",
                  p.lat, p.lon, t.name, walker.distanceAlongM(), trailLengthMeters(t),
                  walker.driftM(), walker.driftTargetM());
    Serial.printf("[pos] %s  %.0f m from trail  fix: %u sats hdop %.1f (%s)  %s\n",
                  corridor.isOutOfPath() ? "OUT_PATH" : "IN_PATH", corridor.lastDistanceM(),
                  q.satellites, q.hdop,
                  fixGate.isTrustworthy(q) ? "trusted" : "REJECTED, corridor frozen",
                  walker.paused() ? "paused" : "walking");
    Serial.printf("[pos] SOS: %s, incident %s%s\n", sosStateName(sosState),
                  sosIncidentActive ? "OPEN" : "none",
                  helpComing ? ", help is on the way" : "");
}

void printStats() {
    Serial.printf("[stats] node=0x%02X rx=%lu delivered=%lu dup=%lu relayed=%lu tx=%lu txFail=%lu\n",
                  myId, (unsigned long)stats.rx, (unsigned long)stats.delivered,
                  (unsigned long)stats.duplicates, (unsigned long)stats.relayed,
                  (unsigned long)stats.tx, (unsigned long)stats.txFail);
    Serial.printf("[stats] queueDrops=%lu filtered=%lu malformed=%lu pollsHeard=%lu pollsMissed=%lu statusAcked=%lu\n",
                  (unsigned long)stats.queueDrops, (unsigned long)stats.filtered,
                  (unsigned long)stats.malformed, (unsigned long)stats.pollsHeard,
                  (unsigned long)stats.pollsMissed, (unsigned long)stats.statusAcked);
}

void printCfg() {
    Serial.printf("[cfg] node id = 0x%02X, channel %u, seq starts at %u\n", myId, WIFI_CHANNEL, nextSeq);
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
    if (haveUploaded) {
        Serial.printf(" %u=uploaded(%08lX)%s", UPLOADED_TRAIL_INDEX,
                      (unsigned long)uploadedPacked.id(),
                      trailIndex == UPLOADED_TRAIL_INDEX ? "*" : "");
    }
    Serial.println();
    Serial.printf("[cfg] checking against trail id %08lX\n", (unsigned long)currentTrailId);
    if (trailAsm.active()) {
        Serial.printf("[cfg] receiving trail %08lX: %u/%u points\n", (unsigned long)trailAsm.id(),
                      trailAsm.received(), trailAsm.expected());
    }
}

void printHelp() {
    Serial.println("[help] id N        set this node's id (2/3/4) and save");
    Serial.println("[help] sos         raise an SOS, retried until the Guide ACKs  |  sosclear");
    Serial.println("[help]             (or the button on GPIO 4: press = SOS, press twice = stand down)");
    Serial.println("[help] buzz on | buzz off   the hiker's own buzzer (GPIO 26)");
    Serial.println("[help] drift M     walk M metres off the trail (0 returns to it)");
    Serial.println("[help] speed M     walking speed in m/s  |  pause | resume | pos");
    Serial.println("[help] trail N     load trail N locally (254 = the uploaded one)");
    Serial.println("[help] fix S H     fake S satellites and HDOP H (e.g. 'fix 3 9' to fail the gate)");
    Serial.println("[help]             (simulator only -- a real fix is judged by the same gate)");
    Serial.println("[help] status      send a STATUS now");
    Serial.println("[help] nbr all | nbr 1 3   fake a chain topology");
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
        printCfg();
        // Announce straight away so the Guide lists this node now, rather than
        // leaving it invisible until the next poll comes round.
        statusReplyAt = millis() + 300;
    } else if (strncmp(line, "nbr all", 7) == 0) {
        nbrAll = true;
        nbrCount = 0;
        prefs.putBool("nbrAll", true);
        printCfg();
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
        printCfg();
    } else if (sscanf(line, "trail %d", &a) == 1) {
        loadTrail((uint8_t)a, true);
        prefs.putUChar("trail", trailIndex);
    } else if (sscanf(line, "drift %d", &a) == 1) {
        walker.setDriftTarget(a);
        Serial.printf("[drift] target %d m\n", a);
    } else if (sscanf(line, "speed %f", &fa) == 1) {
        walkSpeedMps = fa;
        walker.setSpeed(walkSpeedMps);
        Serial.printf("[walk] speed %.1f m/s\n", walkSpeedMps);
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
    } else if (strcmp(line, "buzz on") == 0 || strcmp(line, "buzz off") == 0) {
        buzzerEnabled = line[5] == 'o' && line[6] == 'n';
        if (!buzzerEnabled) noTone(BUZZER_PIN);
        Serial.printf("[buzz] %s\n", buzzerEnabled ? "on" : "off (silent)");
    } else if (strcmp(line, "sosclear") == 0) {
        standDownSos();
    } else if (strcmp(line, "status") == 0) {
        sendStatusToGuide();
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
        printCfg();
    } else if (strcmp(line, "help") == 0) {
        printHelp();
    } else if (line[0] != '\0') {
        Serial.println("[cmd] unknown, type help");
    }
}

// ---------------------------------------------------------------- setup / loop

void setup() {
    Serial.begin(115200);
    delay(500);
    Serial.println("\n[trail] boot");

    pinMode(SOS_LED_PIN, OUTPUT);
    digitalWrite(SOS_LED_PIN, LOW);
    pinMode(SOS_BUTTON_PIN, INPUT_PULLUP);
    pinMode(GPS_ENABLE_PIN, INPUT_PULLUP);
    pinMode(BUZZER_PIN, OUTPUT);
    digitalWrite(BUZZER_PIN, LOW);

    prefs.begin("mesh", false);
    myId = prefs.getUChar("id", 0);
    trailIndex = prefs.getUChar("trail", 0);
    nbrAll = prefs.getBool("nbrAll", true);
    nbrCount = prefs.getBytes("nbr", nbrList, sizeof(nbrList));
    if (nbrCount == 0) nbrAll = true;

    // Random start so a reboot does not replay sequence numbers that peers' de-dup
    // caches still hold, which would make real packets look like duplicates.
    nextSeq = (uint16_t)(esp_random() & 0xFFFF);

    rxQueue = xQueueCreate(16, sizeof(RxItem));

    WiFi.mode(WIFI_STA);
    WiFi.disconnect();
    esp_wifi_set_channel(WIFI_CHANNEL, WIFI_SECOND_CHAN_NONE);

    if (esp_now_init() != ESP_OK) {
        Serial.println("[trail] esp_now_init FAILED");
        while (true) delay(1000);
    }
    esp_now_register_recv_cb(onEspNowRecv);

    esp_now_peer_info_t peer = {};
    memcpy(peer.peer_addr, BROADCAST_MAC, 6);
    peer.channel = WIFI_CHANNEL;
    peer.ifidx = WIFI_IF_STA;
    peer.encrypt = false;
    if (esp_now_add_peer(&peer) != ESP_OK) {
        Serial.println("[trail] add broadcast peer FAILED");
        while (true) delay(1000);
    }

    restoreUploadedTrail();
    // A node that was on an uploaded trail but lost it (flash check failed)
    // falls back to the first compiled trail; its STATUS id then disagrees
    // with the Guide, and the Guide resends the trail.
    if (trailIndex == UPLOADED_TRAIL_INDEX && !haveUploaded) trailIndex = 0;
    loadTrail(trailIndex, true);

    Serial.printf("[trail] MAC %s\n", WiFi.macAddress().c_str());
    if (myId == 0) {
        Serial.println("[trail] NO NODE ID SET. Type: id 2   (2/3/4 for Trail Nodes)");
    } else {
        statusReplyAt = millis() + 1000; // announce on boot
    }
    printCfg();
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

    tickGpsEnable();
    tickGps();
    tickWalker();
    tickPollResponder();
    tickSosButton();
    tickSosRetry();
    tickSosLed();
    tickBuzzer();
    pumpTx();
}
