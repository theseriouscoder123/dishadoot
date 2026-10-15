// DishaDoot Guide Node -- Freenove ESP32-S3.
//
// Board settings (Tools menu):
//   Board            : ESP32S3 Dev Module
//   Partition Scheme : Huge APP (3MB No OTA/1MB SPIFFS)   <-- required, NimBLE does not fit otherwise
//   PSRAM            : OPI PSRAM (or QSPI, per your board)
//
// Wiring:
//   TFT (ILI9341, Arduino_GFX): CS 21, DC 47, RST 14, MOSI 45, SCLK 46, VCC+LED 3V3, GND. MISO unused.
//   microSD: onboard SDMMC 1-bit, CLK 39, CMD 38, D0 40.
//
// Runs the mesh over ESP-NOW (standing in for LoRa) and BLE at the same time, so the
// phone stays connected for the whole trek instead of only before and after it.
//
// Position comes from a SimulatedWalker, not a real GPS, because the demo is indoors
// where no fix is possible.

#include <Arduino.h>
#include <WiFi.h>
#include <esp_random.h>
#include <esp_bt.h>
#include <Preferences.h>
#include <math.h>

#include <Arduino_GFX_Library.h>
#include <SD_MMC.h>
#include <NimBLEDevice.h>

#include "frame.h"
#include "radio.h"
#include "radio_espnow.h"
#include "dedup.h"
#include "priority_queue.h"
#include "corridor.h"
#include "trails.h"
#include "trail_codec.h"
#include "sim_walker.h"
#include "gps_gate.h"

using fs::File;
using namespace mesh;

// ---------------------------------------------------------------- config

constexpr uint8_t WIFI_CHANNEL = 1;
constexpr uint8_t GUIDE_ID = 0x01;
constexpr uint32_t WALK_TICK_MS = 200;
constexpr uint8_t ROSTER_MAX = 8;
// The transport. Swapping this for a LoRa radio is now a change of type
// here plus a driver, rather than an edit at every send site.
EspNowRadio radio(GUIDE_ID, WIFI_CHANNEL);

constexpr int TFT_CS_PIN = 21, TFT_DC_PIN = 47, TFT_RST_PIN = 14, TFT_MOSI_PIN = 45, TFT_CLK_PIN = 46;
constexpr int SD_CLK_PIN = 39, SD_CMD_PIN = 38, SD_D0_PIN = 40;
// One CSV per trek, /treks/t00007.csv, so events from different treks can
// never be mixed up. Number 0 holds any SOS raised between treks. The single
// /trek.csv older firmware wrote is only ever deleted, never written.
constexpr char TREKS_DIR[] = "/treks";
constexpr char LEGACY_LOG_PATH[] = "/trek.csv";
constexpr char CSV_HEADER[] = "ms,event,srcId,seq,lat,lon,pathState,batt,rssi";

#define BLE_NAME          "DishaDoot"
#define BLE_SERVICE_UUID  "a1b2c000-5f6e-4d3c-8b9a-0f1e2d3c4b5a"
#define BLE_CONFIG_UUID   "a1b2c001-5f6e-4d3c-8b9a-0f1e2d3c4b5a"
#define BLE_ROSTER_UUID   "a1b2c002-5f6e-4d3c-8b9a-0f1e2d3c4b5a"
#define BLE_LOG_UUID      "a1b2c003-5f6e-4d3c-8b9a-0f1e2d3c4b5a"

// Phone -> Guide, first byte of a write to the config characteristic.
enum : uint8_t {
    CMD_SET_TRAIL    = 0x01, // [0x01][index]
    CMD_TREK_START   = 0x02, // [0x02]
    CMD_TREK_STOP    = 0x03, // [0x03]
    CMD_SET_DRIFT    = 0x04, // [0x04][nodeId][int16 metres LE]
    CMD_SET_INTERVAL = 0x05, // [0x05][uint16 seconds LE]
    CMD_CLEAR_SOS    = 0x06, // [0x06]
    CMD_REQUEST_LOG  = 0x07, // [0x07][trekNo:u16] -> streams that trek's CSV over the log characteristic
    CMD_SET_ENROLL   = 0x08, // [0x08][nodeId]... -- who is on this trek; empty list = auto
    CMD_SET_SPEED    = 0x09, // [0x09][nodeId or 0xFF][tenthsOfMetrePerSec]

    // Trail upload. Every frame carries the trail id, so the tail of an upload
    // the phone abandoned can never be mixed into the next one.
    CMD_TRAIL_BEGIN  = 0x0A, // [id:u32][count:u16][originLat7:i32][originLon7:i32][nameLen][name]
    CMD_TRAIL_DATA   = 0x0B, // [id:u32][start:u16][n:u8] then n * [x:i16][y:i16]
    CMD_TRAIL_COMMIT = 0x0C, // [id:u32] -- applied only if the CRC of what arrived matches

    CMD_LIST_LOGS    = 0x0D, // [0x0D] -> one LOG_LIST_ENTRY per file, then LOG_LIST_END
    CMD_DELETE_LOG   = 0x0E, // [0x0E][trekNo:u16]; 0xFFFF clears the card
    CMD_TREK_PAUSE   = 0x0F, // [0x0F][1 = pause, 0 = resume]
    CMD_HELP_COMING  = 0x10, // [0x10][nodeId][1 = help is on the way, 0 = withdrawn]
    CMD_GET_STATS    = 0x11, // [0x11] -> a mesh stats packet on the log characteristic
};

// Largest phone write: TRAIL_DATA with the 60 points the app caps it at.
constexpr size_t PHONE_CMD_MAX = 8 + 60 * 4;

// Trail distribution over the mesh. One carousel frame per gap, and only
// while the TX queue is at most half full, so a trail being handed out can
// never delay a STATUS, an ACK or an SOS.
constexpr uint32_t CAROUSEL_GAP_MS = 150;
constexpr uint32_t COMPILED_RESYNC_MS = 5000;
constexpr uint32_t STALE_MS = 30000;

// Guide -> phone, first byte of a log characteristic notification.
constexpr uint8_t LOG_CHUNK = 0xA1;
constexpr uint8_t LOG_END = 0xA0;
constexpr uint8_t LOG_BEGIN = 0xA2;      // [trekNo:u16][size:u32], so the phone can show progress
constexpr uint8_t LOG_LIST_ENTRY = 0xA3; // [trekNo:u16][size:u32][unix:u32][trailId:u32][flags][nameLen][name]
constexpr uint8_t LOG_LIST_END = 0xA4;   // [usedKB:u32][totalKB:u32]
constexpr uint8_t MESH_STATS = 0xA5;     // [ver=1] then 12 x u32, see sendMeshStats()
constexpr uint16_t ALL_LOGS = 0xFFFF;
constexpr size_t LOG_LIST_MAX = 64;      // newest first; older files stay on the card
constexpr size_t LOG_CHUNK_BYTES = 180;
constexpr uint32_t LOG_CHUNK_GAP_MS = 25;
constexpr uint32_t ROSTER_NOTIFY_MS = 1000;

constexpr uint8_t PATH_OUT_BIT = 0x01;
constexpr uint8_t PATH_SOS_BIT = 0x02;
constexpr uint8_t PATH_HELP_BIT = 0x04;

// ---------------------------------------------------------------- colours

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
#define C_BLUE   0x001F

// ---------------------------------------------------------------- state

struct RxItem {
    uint8_t data[MAX_WIRE_LEN];
    uint8_t len;
    int8_t rssi;
    int8_t snr = RadioRx::SNR_NONE;
};

struct NodeState {
    bool valid = false;     // we have heard from it at least once
    bool expected = false;  // the leader says it is on this trek
    double lat = 0.0, lon = 0.0;
    bool outOfPath = false;
    bool sos = false;
    uint8_t battery = 0;
    int8_t rssi = 0;
    uint32_t lastSeenMs = 0;
    uint32_t trailId = 0;   // the trail the node says it is checking against

    // Walking speed, in tenths of m/s. "want" is what the leader asked for;
    // "speed" is what the node last said it is doing. A SET_SPEED is one
    // unacknowledged frame, so the Guide resends until the two agree.
    // speed 0 = never reported (older firmware), and is not chased.
    uint8_t speedT = 0;
    uint8_t wantSpeedT = 0;
    uint8_t walk = 0;       // bit0 walking, bit1 reached the end of the trail
    uint32_t lastSpeedSendMs = 0;

    // Nothing heard for several polls running. A hiker who has stopped
    // transmitting is the shape a fall makes on this system, so it is an
    // alert in its own right rather than a grey "stale" label.
    bool silent = false;

    // The leader told this node, in as many words, that help is coming, and
    // the node has confirmed it in its STATUS.
    bool helpComing = false;
};

struct Stats {
    uint32_t rx = 0, delivered = 0, duplicates = 0, relayed = 0;
    uint32_t tx = 0, txFail = 0, queueDrops = 0, malformed = 0;
    uint32_t pollsSent = 0;
};

Arduino_ESP32SPI* tftBus = new Arduino_ESP32SPI(TFT_DC_PIN, TFT_CS_PIN, TFT_CLK_PIN, TFT_MOSI_PIN, GFX_NOT_DEFINED);
Arduino_ILI9341* gfx = new Arduino_ILI9341(tftBus, TFT_RST_PIN);

QueueHandle_t rxQueue;
Preferences prefs;
DedupCache dedup;
PriorityQueue txQueue;
Stats stats;
NodeState roster[ROSTER_MAX];

SimulatedWalker walker;
CorridorTracker corridor;
FixQualityGate fixGate;
uint8_t trailIndex = 0;
bool wasOutOfPath = false;
uint32_t lastWalkMs = 0;

uint16_t nextSeq = 0;
uint32_t nextTxAt = 0;
bool trekRunning = false;

// Paused by the leader: nobody walks and the trek clock stops, but the trek is
// still running -- setup stays locked, polling, logging and SOS carry on.
bool trekPaused = false;
uint32_t pauseStartedMs = 0;
uint32_t pausedTotalMs = 0;

// Counted while a trek runs, for the "trek complete" screen: alerts that
// started, not frames received, so an SOS retried five times counts once.
uint16_t trekSosCount = 0;
uint16_t trekOffTrailCount = 0;
uint32_t pollIntervalMs = 15000;
uint32_t nextPollAt = 0;

// Before the trek starts, the leader is doing a kit check at the trailhead --
// exactly when they need to see who is alive. Polling only during a trek made
// the roster go blank after 30 s of idling and come back only when a node
// happened to transmit, which reads as a fault rather than as a design.
constexpr uint32_t IDLE_POLL_MS = 10000;

// Held outside the walker because loading a trail rebuilds it. See the same
// variable in TrailNode.ino.
float walkSpeedMps = 1.4f;

// The speed a node gets when nobody has asked for anything else for it: the
// last "everyone" speed. A node that boots mid-way is brought up to it.
uint8_t groupSpeedT = 14;
constexpr uint32_t SPEED_RESEND_MS = 1500;

// Counts treks across reboots (kept in NVS). Carried in every POLL, so a node
// can tell a fresh trek from the one it already walked and line up at the
// trailhead for it, and it names the trek's log file.
uint16_t trekNo = 0;

// The trail uploaded from the phone. Kept in flash across reboots, as on the
// trail nodes, so a Guide restarted mid-trek resumes on the same path.
PackedTrail uploadedPacked;
GeoPoint uploadedPts[MAX_TRAIL_POINTS];
char uploadedName[TRAIL_NAME_MAX + 1] = "Uploaded";
Trail uploadedTrail{uploadedName, uploadedPts, 0};
bool haveUploaded = false;

// Id of the trail the Guide is running. Every node's STATUS is compared with
// it to decide who still needs the trail.
uint32_t currentTrailId = 0;

// An upload in progress from the phone, and the name it arrived with.
TrailAssembler uploadAsm;
char uploadName[TRAIL_NAME_MAX + 1] = "";

int16_t carouselPos = -1; // -1 = BEGIN next, else the chunk index
uint32_t nextCarouselAt = 0;
uint32_t nextResyncAt = 0;
bool distributing = false;

// Phone commands arrive on the NimBLE host task but are applied on the loop
// task, through this queue. Applying them straight from the BLE callback let a
// phone write rewrite the trail while the loop was measuring a node against
// it; now only one task ever touches mesh state.
struct PhoneCmd {
    uint16_t len;
    uint8_t data[PHONE_CMD_MAX];
};
QueueHandle_t phoneQueue;

bool sdReady = false;
uint32_t loggedRows = 0;

// The phone's clock at Start trek (0 if it sent none) and ours at the same
// moment: together they turn every row's millis() into a real time.
uint32_t trekStartUnix = 0;
uint32_t trekStartMs = 0;

// What the "trek complete" screen shows, captured at End trek.
struct TrekResult {
    uint16_t no = 0;
    uint32_t durationS = 0;
    uint8_t hikers = 0, finished = 0;
    uint16_t sos = 0, offTrail = 0;
    char trail[TRAIL_NAME_MAX + 1] = "";
};
TrekResult lastTrek;
bool showComplete = false;
uint32_t completeUntilMs = 0;
constexpr uint32_t COMPLETE_SCREEN_MS = 180000;

// Rows that arrive while the phone is downloading the very file they belong
// in wait here, rather than being written under the reader or lost.
String heldRows;
constexpr size_t HELD_ROWS_MAX = 12 * 1024;

// When the leader has not named a roster, anything that announces itself is taken
// to be on the trek. Once a list is set, a node on it that never reports is shown
// as missing -- which is the only way "who is not here" can be answered at all.
bool enrollmentSet = false;

// BLE
NimBLEServer* bleServer = nullptr;
NimBLECharacteristic* chConfig = nullptr;
NimBLECharacteristic* chRoster = nullptr;
NimBLECharacteristic* chLog = nullptr;
uint8_t trailInfoBuf[180];
size_t trailInfoLen = 0;
bool phoneConnected = false;
uint32_t lastRosterNotifyMs = 0;
File logStream;
bool logStreaming = false;
uint16_t logStreamNo = 0;
uint32_t lastLogChunkMs = 0;

// A card listing in progress, sent one entry per chunk gap.
struct LogListEntry {
    uint16_t no;
    uint32_t size;
    uint32_t unix;
    uint32_t trailId;
    char name[TRAIL_NAME_MAX + 1];
};
LogListEntry logList[LOG_LIST_MAX];
size_t logListCount = 0;
size_t logListPos = 0;
bool logListing = false;

// Display caching: a full repaint blanks the panel for ~76 ms and flickers badly,
// so every region is compared against a snapshot and only redrawn when it changes.
constexpr int ROW_Y0 = 44;
constexpr int ROW_H = 46;
constexpr int MAX_ROWS = 4;

struct RowSnapshot {
    bool used = false;
    uint8_t id = 0;
    bool outOfPath = false, sos = false, stale = false, flashOn = false, missing = false;
    bool silent = false;
    uint8_t battery = 0;
    uint32_t ageS = 0;
    int32_t lat6 = 0, lon6 = 0;
    int8_t rssi = 0;

    bool sameAs(const RowSnapshot& o) const {
        return used == o.used && id == o.id && outOfPath == o.outOfPath && sos == o.sos &&
               stale == o.stale && flashOn == o.flashOn && missing == o.missing &&
               silent == o.silent &&
               battery == o.battery && ageS == o.ageS && lat6 == o.lat6 &&
               lon6 == o.lon6 && rssi == o.rssi;
    }
};

// What the idle and setup screens count. Up here with the other types for
// the same prototype-hoisting reason as RowSnapshot.
struct GroupCounts {
    int heard = 0;     // trail nodes heard in the last 30 s
    int expected = 0;  // trail nodes on the trek list
    int unsynced = 0;  // heard, but still on another trail
};

RowSnapshot rowCache[MAX_ROWS];
char headerCache[72] = "";
char subHeaderCache[72] = "";
bool screenPainted = false;

// Which of the three screens is up. The app is in charge until Start trek:
//   IDLE  -- no phone: mountains, a mast sending radio waves, "connect the app"
//   SETUP -- phone linked, no trek: what the app has configured so far
//   TREK  -- the live roster
// Plain constants rather than an enum: the Arduino IDE hoists prototypes above
// type definitions, and a function taking the enum would not compile.
constexpr uint8_t SCREEN_NONE = 0, SCREEN_IDLE = 1, SCREEN_SETUP = 2, SCREEN_TREK = 3,
                  SCREEN_COMPLETE = 4;
uint8_t screenMode = SCREEN_NONE;
uint32_t lastAnimMs = 0;
uint32_t lastInfoMs = 0;
uint16_t animFrame = 0;

// Idle screen radio waves: radii drawn last frame, so they can be erased.
constexpr int WAVE_COUNT = 3;
int waveDrawn[WAVE_COUNT] = {0, 0, 0};

// 0 = dusk (idle), 1 = sunrise (trek complete). Picks the sky colours, and
// whether there are stars, for everything that restores the background.
uint8_t skyTheme = 0;

// The title's box on whichever scenic screen is up: animation passes behind it
// rather than through the letters, which erasing would otherwise wipe.
int titleW = 196, titleH = 44;

// Trek complete: firework sparks, each a 2x2 dot with a velocity.
constexpr int SPARK_COUNT = 18;
struct Spark {
    float x = 0, y = 0, vx = 0, vy = 0;
    int16_t drawnX = -1, drawnY = -1;
    uint8_t life = 0;
    uint16_t colour = 0;
};
Spark sparks[SPARK_COUNT];
uint32_t nextBurstMs = 0;

// Text regions on the idle and setup screens, redrawn only when they change.
constexpr int INFO_LINES = 6;
char infoCache[INFO_LINES][48];

void logEvent(const char* event, uint8_t srcId, uint16_t seq,
              double lat, double lon, const char* pathState, uint8_t batt, int8_t rssi);
void sendConfigFrame(uint8_t dest, const uint8_t* payload, uint8_t len);
void loadTrail(uint8_t index, bool announce);
void adoptUploadedTrail(const PackedTrail& p, const char* name);
void startLogStream(uint16_t no);
void setEnrollment(const uint8_t* ids, size_t count);
void buildTrailInfo();
void publishTrailInfo();

// ---------------------------------------------------------------- helpers

// Deliberately not up among the globals: the Arduino IDE inserts every
// auto-generated prototype just above the first function body in the file,
// and a body up there puts drawRowSlot(const RowSnapshot&) ahead of the
// struct it names.
const Trail& activeTrail() {
    if (trailIndex == UPLOADED_TRAIL_INDEX && haveUploaded) return uploadedTrail;
    return trails::byIndex(trailIndex);
}

// Time on the trail, with every pause left out.
uint32_t trekElapsedMs() {
    uint32_t now = trekPaused ? pauseStartedMs : millis();
    return now - trekStartMs - pausedTotalMs;
}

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

// Runs in the radio's receive context, so it does nothing but hand the packet
// to the main loop.
void onRadioRx(const RadioRx& rx) {
    RxItem item;
    memcpy(item.data, rx.data, rx.len);
    item.len = rx.len;
    item.rssi = (int8_t)rx.rssiDbm;
    item.snr = rx.snrDb;
    xQueueSend(rxQueue, &item, 0);
}

bool sendFrame(const Frame& f) {
    return radio.sendFrame(f);
}

void scheduleJitter(bool urgent) {
    uint32_t jitter = urgent ? random(0, 30) : random(50, 300);
    uint32_t earliest = millis() + jitter;
    if ((int32_t)(earliest - nextTxAt) > 0) nextTxAt = earliest;
}

bool originate(MsgType t, uint8_t dest, uint8_t ttl, const uint8_t* payload, uint8_t plen) {
    Frame f{};
    f.msgType = t;
    f.srcId = GUIDE_ID;
    f.destId = dest;
    f.seq = nextSeq++;
    f.ttl = ttl;
    f.payloadLen = plen;
    if (plen) memcpy(f.payload, payload, plen);

    dedup.isDuplicate(GUIDE_ID, f.seq, millis());

    if (!txQueue.push(f)) {
        stats.queueDrops++;
        Serial.printf("[tx] QUEUE FULL: %s dropped\n", msgName(t));
        return false;
    }
    scheduleJitter(t == MsgType::SOS_ACK);
    return true;
}

uint8_t buildAck(uint8_t* out, uint8_t ackedSrc, uint16_t ackedSeq) {
    out[0] = ackedSrc;
    memcpy(out + 1, &ackedSeq, 2);
    return 3;
}

// Nothing heard for three polls running is not a blip: it is either a node
// that has failed or a hiker who is no longer where the group can hear them.
// Both are the leader's problem, so the Guide raises it as an alert rather
// than letting the row fade to grey.
constexpr uint8_t SILENT_POLLS = 3;
constexpr uint32_t SILENT_MIN_MS = 25000;

uint32_t silentAfterMs() {
    uint32_t gap = trekRunning ? pollIntervalMs : IDLE_POLL_MS;
    uint32_t after = gap * SILENT_POLLS + 3000;
    return after < SILENT_MIN_MS ? SILENT_MIN_MS : after;
}

// POLL payload: [originId][secondsUntilNextPoll:2][flags][trekNo:2]. The second
// field is the time-synced wake hint that lets a Trail Node sleep instead of
// holding RX open. flags bit0 = a trek is under way: it is how every node learns
// when to set off from the trailhead and when to stop, without a message of its
// own; bit1 = paused, everyone stands still. trekNo tells a new trek from the
// last one, so a node that missed the start broadcast still goes back to the
// trailhead and sets off.
uint8_t buildPoll(uint8_t* out) {
    uint16_t nextIn = (uint16_t)((trekRunning ? pollIntervalMs : IDLE_POLL_MS) / 1000);
    out[0] = GUIDE_ID;
    memcpy(out + 1, &nextIn, 2);
    out[3] = (trekRunning ? 0x01 : 0x00) | (trekRunning && trekPaused ? 0x02 : 0x00);
    memcpy(out + 4, &trekNo, 2);
    return 6;
}

void sendConfigFrame(uint8_t dest, const uint8_t* payload, uint8_t len) {
    originate(MsgType::CONFIG, dest, 4, payload, len);
}

// ---------------------------------------------------------------- SD

void trekLogPath(uint16_t no, char* out, size_t n) {
    snprintf(out, n, "%s/t%05u.csv", TREKS_DIR, (unsigned)no);
}

// "t00007.csv" -> 7; anything else -> -1.
int trekNoFromName(const char* path) {
    const char* slash = strrchr(path, '/');
    const char* name = slash ? slash + 1 : path;
    unsigned no;
    char tail[8];
    if (sscanf(name, "t%5u.%7s", &no, tail) != 2 || strcmp(tail, "csv") != 0) return -1;
    return (int)no;
}

bool initSd() {
    SD_MMC.setPins(SD_CLK_PIN, SD_CMD_PIN, SD_D0_PIN);
    if (!SD_MMC.begin("/sdcard", true) || SD_MMC.cardType() == CARD_NONE) {
        Serial.println("[sd] mount FAILED (card FAT32? seated?)");
        return false;
    }
    Serial.printf("[sd] mounted, %llu MB\n", SD_MMC.cardSize() / (1024ULL * 1024ULL));
    if (!SD_MMC.exists(TREKS_DIR)) SD_MMC.mkdir(TREKS_DIR);

    // Never reuse a number that already has a file, even if NVS was wiped:
    // the next trek would append to an old one.
    int highest = 0, files = 0;
    File dir = SD_MMC.open(TREKS_DIR);
    if (dir) {
        for (File f = dir.openNextFile(); f; f = dir.openNextFile()) {
            int no = trekNoFromName(f.name());
            if (no > highest) highest = no;
            if (no >= 0) files++;
        }
        dir.close();
    }
    if (highest > trekNo) trekNo = (uint16_t)highest;
    Serial.printf("[sd] %d trek files, last trek #%u\n", files, trekNo);
    return true;
}

// Opened at Start trek. The first line pins Guide time to the phone's clock
// and names the trail, so the file explains itself with nothing else around.
void openTrekFile() {
    if (!sdReady) return;
    char path[32];
    trekLogPath(trekNo, path, sizeof(path));
    File f = SD_MMC.open(path, FILE_WRITE); // a reused number starts clean
    if (!f) {
        Serial.printf("[sd] could not create %s\n", path);
        return;
    }
    char name[TRAIL_NAME_MAX + 1];
    strncpy(name, activeTrail().name, TRAIL_NAME_MAX);
    name[TRAIL_NAME_MAX] = '\0';
    for (char* c = name; *c; c++) if (*c == ',' || *c == '\n') *c = ' ';
    f.printf("#trek,%u,%lu,%lu,%08lX,%s\n", (unsigned)trekNo, (unsigned long)trekStartUnix,
             (unsigned long)trekStartMs, (unsigned long)currentTrailId, name);
    f.println(CSV_HEADER);
    f.close();
    loggedRows = 0;
    Serial.printf("[sd] logging trek %u to %s\n", trekNo, path);
}

void appendToFile(const char* path, const char* text, bool withHeader) {
    bool fresh = withHeader && !SD_MMC.exists(path);
    File f = SD_MMC.open(path, FILE_APPEND);
    if (!f) return;
    if (fresh) {
        f.println("#alerts");
        f.println(CSV_HEADER);
    }
    f.print(text);
    f.close();
}

// During a trek every row goes to that trek's file. Between treks only an
// alert is kept -- polling a group standing at the trailhead is not a record
// anyone needs -- and it goes to file 0.
void logEvent(const char* event, uint8_t srcId, uint16_t seq,
              double lat, double lon, const char* pathState, uint8_t batt, int8_t rssi) {
    if (!sdReady) return;
    // Kept even between treks: an alert at the trailhead is still an alert.
    bool alert = strcmp(event, "SOS") == 0 || strcmp(event, "SOS_ACK") == 0 ||
                 strcmp(event, "SILENT") == 0 || strcmp(event, "HEARD") == 0 ||
                 strcmp(event, "HELP_COMING") == 0;
    if (!trekRunning && !alert) return;
    uint16_t no = trekRunning ? trekNo : 0;

    char line[128];
    snprintf(line, sizeof(line), "%lu,%s,%u,%u,%.6f,%.6f,%s,%u,%d\n",
             (unsigned long)millis(), event, srcId, seq, lat, lon, pathState, batt, rssi);

    if (logStreaming && logStreamNo == no) {
        if (heldRows.length() + strlen(line) < HELD_ROWS_MAX) heldRows += line;
        return;
    }
    char path[32];
    trekLogPath(no, path, sizeof(path));
    appendToFile(path, line, no == 0);
    loggedRows++;
}

void flushHeldRows() {
    if (heldRows.length() == 0) return;
    char path[32];
    trekLogPath(logStreamNo, path, sizeof(path));
    appendToFile(path, heldRows.c_str(), logStreamNo == 0);
    heldRows = "";
}

// ---------------------------------------------------------------- roster

void rosterUpdate(uint8_t id, const Frame& f, int8_t rssi) {
    if (id == 0 || id >= ROSTER_MAX) return;
    NodeState& n = roster[id];
    if (!n.valid && enrollmentSet && !n.expected) {
        Serial.printf("[roster] node 0x%02X is talking but is not on the trek list\n", id);
    }
    if (n.silent) {
        n.silent = false;
        Serial.printf("[silence] node 0x%02X is back\n", id);
        logEvent("HEARD", id, 0, n.lat, n.lon, "HEARD", n.battery, rssi);
    }
    n.valid = true;
    if (!enrollmentSet) n.expected = true;
    n.lastSeenMs = millis();
    n.rssi = rssi;

    if (f.msgType == MsgType::STATUS && f.payloadLen >= 14) {
        int32_t lat, lon;
        memcpy(&lat, f.payload, 4);
        memcpy(&lon, f.payload + 4, 4);
        n.lat = lat / 1e6;
        n.lon = lon / 1e6;
        bool out = (f.payload[8] & PATH_OUT_BIT) != 0;
        bool sos = (f.payload[8] & PATH_SOS_BIT) != 0;
        n.helpComing = (f.payload[8] & PATH_HELP_BIT) != 0;
        if (trekRunning && out && !n.outOfPath) trekOffTrailCount++;
        if (trekRunning && sos && !n.sos) trekSosCount++;
        n.outOfPath = out;
        // The node's own view of its incident wins, so standing one down clears it here.
        n.sos = sos;
        n.battery = f.payload[9];
        // Older node firmware sends 14 bytes and no id; 0 never matches a
        // real trail, so such a node shows as not holding the trail.
        n.trailId = 0;
        if (f.payloadLen >= 18) memcpy(&n.trailId, f.payload + 14, 4);
        if (f.payloadLen >= 20) {
            n.speedT = f.payload[18];
            n.walk = f.payload[19];
            if (n.wantSpeedT == 0) n.wantSpeedT = groupSpeedT;
            // The node disagrees with what the leader asked for: the SET_SPEED
            // was lost, or the node rebooted. Say it again.
            uint32_t now = millis();
            if (n.speedT != n.wantSpeedT && now - n.lastSpeedSendMs >= SPEED_RESEND_MS) {
                n.lastSpeedSendMs = now;
                uint8_t p[2] = {static_cast<uint8_t>(ConfigType::SET_SPEED), n.wantSpeedT};
                sendConfigFrame(id, p, 2);
                Serial.printf("[speed] node 0x%02X walks %.1f m/s, wants %.1f -- resending\n",
                              id, n.speedT / 10.0f, n.wantSpeedT / 10.0f);
            }
        }
        logEvent("STATUS", id, f.seq, n.lat, n.lon,
                 n.sos ? "SOS" : (n.outOfPath ? "OUT_PATH" : "IN_PATH"), n.battery, rssi);
    } else if (f.msgType == MsgType::SOS) {
        if (trekRunning && !n.sos) trekSosCount++;
        n.sos = true;
        if (f.payloadLen >= 8) {
            int32_t lat, lon;
            memcpy(&lat, f.payload, 4);
            memcpy(&lon, f.payload + 4, 4);
            n.lat = lat / 1e6;
            n.lon = lon / 1e6;
        }
        logEvent("SOS", id, f.seq, n.lat, n.lon, "SOS", n.battery, rssi);
    }
}

// The leader carries a node too, so the Guide belongs on its own roster.
void setEnrollment(const uint8_t* ids, size_t count) {
    for (uint8_t i = 1; i < ROSTER_MAX; i++) roster[i].expected = false;
    roster[GUIDE_ID].expected = true;

    enrollmentSet = count > 0;
    for (size_t i = 0; i < count; i++) {
        if (ids[i] >= 1 && ids[i] < ROSTER_MAX) roster[ids[i]].expected = true;
    }

    if (!enrollmentSet) {
        // Back to auto: anything already heard stays on the trek.
        for (uint8_t i = 1; i < ROSTER_MAX; i++) {
            if (roster[i].valid) roster[i].expected = true;
        }
        Serial.println("[enroll] auto -- any node that reports is on the trek");
        return;
    }

    Serial.print("[enroll] trek roster:");
    for (uint8_t i = 1; i < ROSTER_MAX; i++) {
        if (roster[i].expected) Serial.printf(" 0x%02X%s", i, roster[i].valid ? "" : "(missing)");
    }
    Serial.println();
}

void rosterUpdateSelf() {
    NodeState& n = roster[GUIDE_ID];
    GeoPoint p = walker.position();
    n.valid = true;
    n.expected = true;
    n.lat = p.lat;
    n.lon = p.lon;
    n.outOfPath = corridor.isOutOfPath();
    n.battery = 92;
    n.rssi = 0;
    n.lastSeenMs = millis();
    n.trailId = currentTrailId;
    n.speedT = n.wantSpeedT = (uint8_t)(walkSpeedMps * 10.0f + 0.5f);
    bool arrived = walker.arrived();
    n.walk = (walker.paused() || arrived ? 0 : 0x01) | (arrived ? 0x02 : 0);
}

void printRoster() {
    Serial.printf("[roster] enrollment: %s\n", enrollmentSet ? "trek list set" : "auto");
    Serial.println("[roster] node  state     batt  rssi  age   position");
    for (uint8_t i = 1; i < ROSTER_MAX; i++) {
        NodeState& n = roster[i];
        if (!n.valid && !n.expected) continue;
        if (!n.valid) {
            Serial.printf("[roster] 0x%02X  MISSING   -- on the trek list, never reported in\n", i);
            continue;
        }
        Serial.printf("[roster] 0x%02X  %-8s  %3u%%  %4d  %3lus  %.6f, %.6f%s\n",
                      i, n.silent ? "SILENT" : (n.sos ? "SOS" : (n.outOfPath ? "OUT_PATH" : "IN_PATH")),
                      n.battery, n.rssi, (unsigned long)((millis() - n.lastSeenMs) / 1000),
                      n.lat, n.lon, n.expected ? "" : "  (not on the trek list)");
    }
}

// ---------------------------------------------------------------- display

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

void drawRowSlot(int slot, const RowSnapshot& s) {
    int w = gfx->width();
    int y = ROW_Y0 + slot * ROW_H;
    char buf[48];

    if (!s.used) {
        gfx->fillRect(0, y, w, ROW_H, C_BLACK);
        return;
    }

    uint16_t bg = C_BLACK, fg = C_GREEN;
    const char* state = "IN_PATH";
    if (s.outOfPath) { fg = C_ORANGE; state = "OUT_PATH"; }
    if (s.sos) { state = "SOS"; fg = C_WHITE; bg = s.flashOn ? C_RED : C_MAROON; }
    if (s.stale && !s.sos) { fg = C_LGREY; state = "no signal"; }
    // Silence is what a fall looks like from here, so it is an alert.
    if (s.silent && !s.sos) {
        state = "LOST CONTACT";
        fg = C_WHITE;
        bg = s.flashOn ? C_RED : C_MAROON;
    }
    if (s.missing) { fg = C_RED; state = "MISSING"; bg = C_BLACK; }

    gfx->fillRect(0, y, w, ROW_H - 2, bg);
    gfx->drawFastHLine(0, y + ROW_H - 1, w, C_DGREY);

    snprintf(buf, sizeof(buf), "%02X", s.id);
    tftText(buf, 8, y + 4, 3, s.id == GUIDE_ID ? C_YELLOW : fg, bg);
    tftText(state, 8, y + 30, 1, fg, bg);

    if (s.missing) {
        tftText("on the trek list,", 60, y + 10, 1, C_RED, bg);
        tftText("never reported in", 60, y + 22, 1, C_RED, bg);
        return;
    }

    snprintf(buf, sizeof(buf), "%.5f", s.lat6 / 1e6);
    tftText(buf, 60, y + 4, 1, C_LGREY, bg);
    snprintf(buf, sizeof(buf), "%.5f", s.lon6 / 1e6);
    tftText(buf, 60, y + 16, 1, C_LGREY, bg);
    snprintf(buf, sizeof(buf), "%lus ago  %ddBm ", (unsigned long)s.ageS, s.rssi);
    tftText(buf, 60, y + 30, 1, s.stale ? C_ORANGE : C_LGREY, bg);

    int barX = w - 74;
    int fill = (62 * s.battery) / 100;
    uint16_t barC = s.battery > 50 ? C_GREEN : (s.battery > 25 ? C_YELLOW : C_RED);
    gfx->drawRect(barX, y + 8, 66, 16, C_WHITE);
    gfx->fillRect(barX + 2, y + 10, fill, 12, barC);
    gfx->fillRect(barX + 2 + fill, y + 10, 62 - fill, 12, bg);
    snprintf(buf, sizeof(buf), "%u%% ", s.battery);
    tftText(buf, barX + 20, y + 28, 1, C_WHITE, bg);
}

// ---- scenery

#define RGB565(r, g, b) ((uint16_t)((((r) & 0xF8) << 8) | (((g) & 0xFC) << 3) | ((b) >> 3)))

constexpr uint16_t C_PANEL = RGB565(10, 14, 22);
constexpr uint16_t C_CYAN = RGB565(90, 220, 255);
constexpr uint16_t C_TRAILGREEN = RGB565(76, 195, 138);

// Mountain ridges as (x, y) control points across the 320 px width. The back
// range is paler, as distance makes it; the front one carries the mast.
const int16_t RIDGE_BACK[] = {0, 150, 40, 118, 78, 136, 122, 92, 162, 124, 204, 98,
                              246, 132, 288, 104, 320, 126};
const int16_t RIDGE_FRONT[] = {0, 192, 52, 160, 96, 180, 150, 116, 204, 166, 252, 146,
                               292, 174, 320, 160};
constexpr int RIDGE_BACK_N = sizeof(RIDGE_BACK) / sizeof(RIDGE_BACK[0]) / 2;
constexpr int RIDGE_FRONT_N = sizeof(RIDGE_FRONT) / sizeof(RIDGE_FRONT[0]) / 2;
constexpr int MAST_X = 150, MAST_BASE_Y = 116, MAST_TOP_Y = 84;
constexpr int SNOWLINE_Y = 132;
constexpr int PANEL_Y = 190;
constexpr int COMPLETE_PANEL_Y = 166;
constexpr int SUN_X = 262, SUN_Y = 118;

int ridgeY(const int16_t* pts, int n, int x) {
    for (int i = 0; i < n - 1; i++) {
        int x0 = pts[i * 2], y0 = pts[i * 2 + 1], x1 = pts[i * 2 + 2], y1 = pts[i * 2 + 3];
        if (x >= x0 && x <= x1) return y0 + (y1 - y0) * (x - x0) / (x1 - x0 == 0 ? 1 : x1 - x0);
    }
    return pts[n * 2 - 1];
}

// Dusk: deep navy at the top warming to violet at the horizon.
// Sunrise: clear blue at the top, gold at the horizon.
uint16_t skyColour(int y) {
    int t = y > 190 ? 190 : y;
    if (skyTheme == 1) {
        return RGB565(60 + t * 190 / 190, 110 + t * 70 / 190, 200 - t * 110 / 190);
    }
    return RGB565(8 + t * 60 / 190, 12 + t * 26 / 190, 40 + t * 60 / 190);
}

// A fixed scatter of stars, the same every time, so erasing a wave can put
// back exactly the star it crossed.
bool isStar(int x, int y) {
    if (skyTheme != 0 || y > 105) return false;
    uint32_t h = (uint32_t)x * 73856093u ^ (uint32_t)y * 19349663u;
    return (h % 211u) == 0;
}

bool isSky(int x, int y) {
    if (x < titleW && y < titleH) return false;
    // The sunrise's sun is scenery too: a spark erased over it must not
    // leave a hole of sky.
    if (skyTheme == 1 && (x - SUN_X) * (x - SUN_X) + (y - SUN_Y) * (y - SUN_Y) <= 24 * 24) return false;
    return y < ridgeY(RIDGE_BACK, RIDGE_BACK_N, x) && y < ridgeY(RIDGE_FRONT, RIDGE_FRONT_N, x) &&
           !(x >= MAST_X - 5 && x <= MAST_X + 5 && y >= MAST_TOP_Y - 3);
}

uint16_t backgroundAt(int x, int y) {
    return isStar(x, y) ? RGB565(200, 200, 230) : skyColour(y);
}

// Drawn column by column: a ridge is a vertical line from its crest down, with
// snow on anything that rises above the snowline.
void drawRange(const int16_t* pts, int n, uint16_t rock, uint16_t snow, int bottom) {
    for (int x = 0; x < 320; x++) {
        int top = ridgeY(pts, n, x);
        if (top >= bottom) continue;
        int snowTo = top;
        if (top < SNOWLINE_Y) {
            snowTo = top + 4 + (SNOWLINE_Y - top) / 3 + ((x * 7) % 5);
            if (snowTo > bottom) snowTo = bottom;
            gfx->drawFastVLine(x, top, snowTo - top, snow);
        }
        gfx->drawFastVLine(x, snowTo, bottom - snowTo, rock);
    }
}

void drawMast() {
    uint16_t steel = RGB565(170, 180, 200);
    gfx->drawLine(MAST_X - 4, MAST_BASE_Y, MAST_X, MAST_TOP_Y, steel);
    gfx->drawLine(MAST_X + 4, MAST_BASE_Y, MAST_X, MAST_TOP_Y, steel);
    for (int y = MAST_BASE_Y - 6; y > MAST_TOP_Y + 4; y -= 7) {
        int half = (y - MAST_TOP_Y) * 4 / (MAST_BASE_Y - MAST_TOP_Y);
        gfx->drawFastHLine(MAST_X - half, y, half * 2 + 1, steel);
    }
}

// One radio wave: an arc above the mast, 120 degrees wide, two pixels thick.
// With erase it restores whatever sky or star was underneath.
void drawWave(int r, bool erase) {
    if (r <= 0) return;
    uint16_t c = 0;
    if (!erase) {
        int fade = r * 2 > 60 ? 60 : r * 2; // fainter as it spreads
        c = RGB565(90 + (60 - fade), 220 - fade * 2, 255 - fade);
    }
    int steps = r * 2 + 8;
    for (int rr = r; rr <= r + 1; rr++) {
        for (int i = 0; i <= steps; i++) {
            float a = (-60.0f + 120.0f * i / steps) * DEG_TO_RAD;
            int x = MAST_X + (int)lroundf(rr * sinf(a));
            int y = MAST_TOP_Y - 2 - (int)lroundf(rr * cosf(a));
            if (x < 0 || x >= 320 || y < 0 || !isSky(x, y)) continue;
            gfx->drawPixel(x, y, erase ? backgroundAt(x, y) : c);
        }
    }
}

// Right-aligned or plain text in a fixed band, redrawn only when it changed.
void infoLine(int slot, const char* text, int x, int y, uint8_t size, uint16_t fg, uint16_t bg,
              int clearW) {
    if (strncmp(infoCache[slot], text, sizeof(infoCache[slot]) - 1) == 0) return;
    strncpy(infoCache[slot], text, sizeof(infoCache[slot]) - 1);
    infoCache[slot][sizeof(infoCache[slot]) - 1] = '\0';
    gfx->fillRect(x, y, clearW, 8 * size, bg);
    tftText(text, x, y, size, fg, bg);
}

// ---- counts the idle and setup screens show

GroupCounts groupCounts() {
    GroupCounts g;
    uint32_t now = millis();
    for (uint8_t id = 1; id < ROSTER_MAX; id++) {
        if (id == GUIDE_ID) continue;
        const NodeState& n = roster[id];
        bool fresh = n.valid && now - n.lastSeenMs <= STALE_MS;
        if (n.expected) g.expected++;
        if (fresh) g.heard++;
        if (fresh && n.trailId != currentTrailId) g.unsynced++;
    }
    return g;
}

// ---- IDLE: no phone yet

void paintIdle() {
    skyTheme = 0;
    titleW = 196;
    titleH = 44;
    for (int y = 0; y < PANEL_Y; y += 4) gfx->fillRect(0, y, 320, 4, skyColour(y));
    for (int y = 0; y < 106; y++) {
        for (int x = 0; x < 320; x++) {
            if (isStar(x, y)) gfx->drawPixel(x, y, backgroundAt(x, y));
        }
    }
    drawRange(RIDGE_BACK, RIDGE_BACK_N, RGB565(64, 72, 112), RGB565(200, 206, 225), PANEL_Y);
    drawRange(RIDGE_FRONT, RIDGE_FRONT_N, RGB565(24, 32, 50), RGB565(235, 240, 250), PANEL_Y);
    drawMast();

    gfx->fillRect(0, PANEL_Y, 320, 240 - PANEL_Y, C_PANEL);
    gfx->drawFastHLine(0, PANEL_Y, 320, C_TRAILGREEN);

    gfx->setTextSize(3);
    gfx->setTextColor(C_WHITE);
    gfx->setCursor(10, 8);
    gfx->print("DISHADOOT");
    gfx->setTextSize(1);
    gfx->setTextColor(RGB565(190, 190, 220));
    gfx->setCursor(12, 34);
    gfx->print("mesh safety for hiking groups");

    tftText("Open the DishaDoot app", 10, PANEL_Y + 7, 2, C_WHITE, C_PANEL);
    for (int i = 0; i < WAVE_COUNT; i++) waveDrawn[i] = 0;
}

void tickIdle(uint32_t now) {
    // Waves: every 70 ms each moves out two pixels; three of them, evenly
    // spaced, so one is always leaving the mast as another fades at the edge.
    // 34 px at most keeps them clear of the title.
    if (now - lastAnimMs >= 70) {
        lastAnimMs = now;
        animFrame++;
        for (int i = 0; i < WAVE_COUNT; i++) {
            int r = 6 + (int)((animFrame * 2 + i * 10) % 30);
            drawWave(waveDrawn[i], true);
            drawWave(r, false);
            waveDrawn[i] = r;
        }
        // The mast light blinks once a second.
        bool on = (now / 500) % 2;
        gfx->fillCircle(MAST_X, MAST_TOP_Y - 1, 2, on ? C_RED : RGB565(90, 20, 20));
        // A pulse beside "advertising", in step with the waves.
        int pr = 2 + (animFrame / 2) % 4;
        gfx->fillCircle(304, PANEL_Y + 34, 6, C_PANEL);
        gfx->fillCircle(304, PANEL_Y + 34, pr, C_BLUE);
    }

    if (now - lastInfoMs < 500) return;
    lastInfoMs = now;
    GroupCounts g = groupCounts();
    char buf[64];
    snprintf(buf, sizeof(buf), "Bluetooth: %s   Card %s", BLE_NAME, sdReady ? "ok" : "--");
    infoLine(0, buf, 10, PANEL_Y + 29, 1, RGB565(150, 190, 255), C_PANEL, 280);
    snprintf(buf, sizeof(buf), "%d node%s heard  -  %.24s", g.heard, g.heard == 1 ? "" : "s",
             activeTrail().name);
    infoLine(1, buf, 10, PANEL_Y + 40, 1, RGB565(150, 160, 170), C_PANEL, 280);
}

// ---- SETUP: the phone is configuring

constexpr int SETUP_ROW_Y = 70;
constexpr int SETUP_ROW_H = 24;

void paintSetup() {
    gfx->fillScreen(C_PANEL);
    // A slice of the same dusk, with the front range across it, as a header.
    for (int y = 0; y < 56; y += 4) gfx->fillRect(0, y, 320, 4, skyColour(y * 3));
    for (int x = 0; x < 320; x++) {
        int top = 56 - (240 - ridgeY(RIDGE_FRONT, RIDGE_FRONT_N, x)) / 5;
        gfx->drawFastVLine(x, top, 56 - top, RGB565(24, 32, 50));
    }
    gfx->drawFastHLine(0, 56, 320, C_TRAILGREEN);
    tftText("SETUP MODE", 10, 8, 2, C_WHITE, skyColour(8 * 3));

    // Phone and Guide, with a link between them that animates.
    gfx->drawRoundRect(214, 6, 14, 24, 3, C_WHITE);
    gfx->drawFastHLine(219, 27, 4, C_WHITE);
    gfx->drawRect(290, 12, 18, 18, C_WHITE);
    gfx->drawFastVLine(304, 4, 8, C_WHITE);
    gfx->fillCircle(304, 4, 2, C_TRAILGREEN);

    const char* labels[] = {"Trail", "Group", "Sync", "Speed", "Poll"};
    for (int i = 0; i < 5; i++) {
        tftText(labels[i], 10, SETUP_ROW_Y + i * SETUP_ROW_H + 4, 1, RGB565(140, 150, 160), C_PANEL);
    }
    gfx->drawFastHLine(0, 212, 320, RGB565(40, 50, 60));
    tftText("Start the trek from the app", 10, 222, 1, RGB565(190, 200, 210), C_PANEL);
}

void tickSetup(uint32_t now) {
    if (now - lastAnimMs >= 120) {
        lastAnimMs = now;
        animFrame++;
        // Dots travelling phone -> Guide: configuration flowing in.
        for (int i = 0; i < 5; i++) {
            int x = 236 + i * 10;
            bool lit = (animFrame % 5) == (uint16_t)i;
            gfx->fillCircle(x, 20, 2, lit ? C_CYAN : RGB565(40, 60, 80));
        }
        bool on = (now / 600) % 2;
        gfx->fillTriangle(300, 222, 300, 230, 306, 226, on ? C_TRAILGREEN : C_PANEL);
    }

    if (now - lastInfoMs < 400) return;
    lastInfoMs = now;
    GroupCounts g = groupCounts();
    char buf[48];
    const int vx = 70, w = 245;
    uint16_t fg = C_WHITE;

    snprintf(buf, sizeof(buf), "%.20s", activeTrail().name);
    infoLine(0, buf, vx, SETUP_ROW_Y, 2, fg, C_PANEL, w);

    if (enrollmentSet) {
        snprintf(buf, sizeof(buf), "%d of %d reporting", g.heard, g.expected);
    } else {
        snprintf(buf, sizeof(buf), "%d reporting", g.heard);
    }
    infoLine(1, buf, vx, SETUP_ROW_Y + SETUP_ROW_H, 2,
             enrollmentSet && g.heard < g.expected ? C_ORANGE : fg, C_PANEL, w);

    if (g.unsynced == 0) {
        snprintf(buf, sizeof(buf), "everyone has it");
    } else {
        snprintf(buf, sizeof(buf), "sending to %d", g.unsynced);
    }
    infoLine(2, buf, vx, SETUP_ROW_Y + SETUP_ROW_H * 2, 2,
             g.unsynced ? C_ORANGE : C_TRAILGREEN, C_PANEL, w);

    snprintf(buf, sizeof(buf), "%.1f m/s", groupSpeedT / 10.0f);
    infoLine(3, buf, vx, SETUP_ROW_Y + SETUP_ROW_H * 3, 2, fg, C_PANEL, w);

    snprintf(buf, sizeof(buf), "%lus  Card %s", (unsigned long)(pollIntervalMs / 1000),
             sdReady ? "ok" : "--");
    infoLine(4, buf, vx, SETUP_ROW_Y + SETUP_ROW_H * 4, 2, sdReady ? fg : C_ORANGE, C_PANEL, w);
}

// ---- TREK: the live roster

void tickTrek(uint32_t now) {
    int w = gfx->width();

    // Time on the trail, not time since the Guide booted.
    uint32_t el = trekElapsedMs() / 1000;
    // Paused: the clock stops and the band turns amber, flashing "PAUSED".
    bool pausedOn = trekPaused && (now / 700) % 2;
    char header[72];
    snprintf(header, sizeof(header), "%s|%lu|%d|%d", activeTrail().name, (unsigned long)el,
             trekPaused ? 1 : 0, pausedOn ? 1 : 0);
    if (strcmp(header, headerCache) != 0) {
        strncpy(headerCache, header, sizeof(headerCache) - 1);
        uint16_t hb = trekPaused ? RGB565(150, 90, 0) : C_NAVY;
        gfx->fillRect(0, 0, w, 26, hb);
        char name[24];
        snprintf(name, sizeof(name), "#%u %.14s", (unsigned)trekNo, activeTrail().name);
        tftText(trekPaused ? (pausedOn ? "PAUSED" : "") : name, 6, 5, 2, C_WHITE, hb);
        char buf[24];
        snprintf(buf, sizeof(buf), "%lu:%02lu:%02lu", (unsigned long)(el / 3600),
                 (unsigned long)((el / 60) % 60), (unsigned long)(el % 60));
        tftRight(buf, w - 6, 6, 2, C_WHITE, hb);
    }

    char sub[72];
    snprintf(sub, sizeof(sub), "%s poll %lus SD %s %lu rows BLE %s",
             trekPaused ? "PAUSED" : "TREK", (unsigned long)(pollIntervalMs / 1000), sdReady ? "ok" : "--",
             (unsigned long)loggedRows, phoneConnected ? "linked" : "adv");
    if (strcmp(sub, subHeaderCache) != 0) {
        strncpy(subHeaderCache, sub, sizeof(subHeaderCache) - 1);
        gfx->fillRect(0, 28, w, 12, C_BLACK);
        tftText(sub, 6, 30, 1, phoneConnected ? C_BLUE : C_LGREY, C_BLACK);
    }

    bool flashOn = (now / 400) % 2;
    int slot = 0;
    for (uint8_t i = 1; i < ROSTER_MAX && slot < MAX_ROWS; i++) {
        NodeState& n = roster[i];
        if (!n.valid && !n.expected) continue;

        RowSnapshot s;
        s.used = true;
        s.id = i;
        s.missing = !n.valid;
        s.ageS = n.valid ? (now - n.lastSeenMs) / 1000 : 0;
        s.stale = n.valid && s.ageS > 30;
        s.silent = n.silent;
        s.outOfPath = n.outOfPath;
        s.sos = n.sos;
        s.flashOn = (n.sos || n.silent) ? flashOn : false;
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
}

// ---- TREK COMPLETE: shown after End trek

void drawSummitFlag(bool wave) {
    // Pole from the summit up, then a pennant that flutters between two shapes.
    const int px = MAST_X, top = MAST_BASE_Y - 30;
    for (int y = top - 1; y <= top + 13; y++) {
        for (int x = px + 1; x <= px + 22; x++) {
            if (isSky(x, y)) gfx->drawPixel(x, y, backgroundAt(x, y));
        }
    }
    gfx->drawFastVLine(px, top, MAST_BASE_Y - top, RGB565(230, 230, 230));
    uint16_t c = C_TRAILGREEN;
    if (wave) {
        gfx->fillTriangle(px + 1, top, px + 1, top + 12, px + 21, top + 5, c);
    } else {
        gfx->fillTriangle(px + 1, top, px + 1, top + 12, px + 19, top + 8, c);
    }
}

void burst() {
    // A firework somewhere in the open sky to the right of the title.
    float cx = 190 + random(0, 110), cy = 56 + random(0, 30);
    static const uint16_t palette[] = {C_YELLOW, C_WHITE, RGB565(255, 120, 160),
                                       RGB565(120, 220, 255), C_TRAILGREEN};
    uint16_t colour = palette[random(0, 5)];
    for (int i = 0; i < SPARK_COUNT; i++) {
        float a = i * (2.0f * PI / SPARK_COUNT);
        float v = 1.6f + (i % 3) * 0.5f;
        sparks[i].x = cx;
        sparks[i].y = cy;
        sparks[i].vx = v * cosf(a);
        sparks[i].vy = v * sinf(a);
        sparks[i].life = 16 + random(0, 6);
        sparks[i].colour = colour;
    }
}

void eraseSpark(Spark& p) {
    if (p.drawnX < 0) return;
    for (int dy = 0; dy < 2; dy++) {
        for (int dx = 0; dx < 2; dx++) {
            int x = p.drawnX + dx, y = p.drawnY + dy;
            if (x >= 0 && x < 320 && y >= 0 && isSky(x, y)) gfx->drawPixel(x, y, backgroundAt(x, y));
        }
    }
    p.drawnX = -1;
}

void paintComplete() {
    skyTheme = 1;
    titleW = 250;
    titleH = 50;
    for (int y = 0; y < COMPLETE_PANEL_Y; y += 4) gfx->fillRect(0, y, 320, 4, skyColour(y));
    // The sun, low behind the right-hand range.
    gfx->fillCircle(SUN_X, SUN_Y, 22, RGB565(255, 214, 120));
    drawRange(RIDGE_BACK, RIDGE_BACK_N, RGB565(118, 96, 140), RGB565(255, 236, 225), COMPLETE_PANEL_Y);
    drawRange(RIDGE_FRONT, RIDGE_FRONT_N, RGB565(52, 50, 80), RGB565(255, 250, 245), COMPLETE_PANEL_Y);
    drawSummitFlag(false);

    gfx->fillRect(0, COMPLETE_PANEL_Y, 320, 240 - COMPLETE_PANEL_Y, C_PANEL);
    gfx->drawFastHLine(0, COMPLETE_PANEL_Y, 320, C_TRAILGREEN);

    gfx->setTextSize(3);
    gfx->setTextColor(C_WHITE);
    gfx->setCursor(10, 8);
    gfx->print("TREK COMPLETE");
    gfx->setTextSize(1);
    gfx->setCursor(12, 36);
    // Only claimed when it is true: this is a safety device.
    bool allHome = lastTrek.hikers > 0 && lastTrek.finished == lastTrek.hikers && lastTrek.sos == 0;
    gfx->print(allHome ? "everyone reached the end -- well done" : "well done, team");

    char buf[48];
    snprintf(buf, sizeof(buf), "#%u %.18s", (unsigned)lastTrek.no, lastTrek.trail);
    tftText(buf, 10, COMPLETE_PANEL_Y + 8, 2, C_WHITE, C_PANEL);
    uint32_t d = lastTrek.durationS;
    snprintf(buf, sizeof(buf), "%lu:%02lu:%02lu   %u/%u home", (unsigned long)(d / 3600),
             (unsigned long)((d / 60) % 60), (unsigned long)(d % 60), lastTrek.finished,
             lastTrek.hikers);
    tftText(buf, 10, COMPLETE_PANEL_Y + 30, 2, C_TRAILGREEN, C_PANEL);
    snprintf(buf, sizeof(buf), "%u SOS  -  %u off-trail  -  summary in the app",
             lastTrek.sos, lastTrek.offTrail);
    tftText(buf, 10, COMPLETE_PANEL_Y + 56, 1,
            lastTrek.sos ? C_ORANGE : RGB565(170, 180, 190), C_PANEL);

    for (int i = 0; i < SPARK_COUNT; i++) sparks[i] = Spark();
    nextBurstMs = 0;
}

void tickComplete(uint32_t now) {
    if (now - lastAnimMs < 60) return;
    lastAnimMs = now;
    animFrame++;
    if (animFrame % 8 == 0) drawSummitFlag((animFrame / 8) % 2);

    if ((int32_t)(now - nextBurstMs) >= 0) {
        for (int i = 0; i < SPARK_COUNT; i++) eraseSpark(sparks[i]);
        burst();
        nextBurstMs = now + 1400 + random(0, 800);
    }
    for (int i = 0; i < SPARK_COUNT; i++) {
        Spark& p = sparks[i];
        eraseSpark(p);
        if (p.life == 0) continue;
        p.life--;
        p.x += p.vx;
        p.y += p.vy;
        p.vy += 0.12f; // a little gravity, so the burst droops
        int x = (int)p.x, y = (int)p.y;
        if (p.life == 0 || x < 0 || x > 318 || y < 0 || y > COMPLETE_PANEL_Y - 2) {
            p.life = 0;
            continue;
        }
        bool drew = false;
        for (int dy = 0; dy < 2; dy++) {
            for (int dx = 0; dx < 2; dx++) {
                if (isSky(x + dx, y + dy)) {
                    gfx->drawPixel(x + dx, y + dy, p.colour);
                    drew = true;
                }
            }
        }
        if (drew) {
            p.drawnX = x;
            p.drawnY = y;
        }
    }
}

// The trek screen outranks the others: a phone dropping mid-trek must not
// take the roster off the leader's screen.
void tickDisplay() {
    uint32_t now = millis();
    if (showComplete && (int32_t)(now - completeUntilMs) >= 0) showComplete = false;
    uint8_t want = trekRunning     ? SCREEN_TREK
                   : showComplete  ? SCREEN_COMPLETE
                   : phoneConnected ? SCREEN_SETUP
                                    : SCREEN_IDLE;
    if (want != screenMode || !screenPainted) {
        screenMode = want;
        screenPainted = true;
        headerCache[0] = subHeaderCache[0] = '\0';
        for (int i = 0; i < MAX_ROWS; i++) rowCache[i] = RowSnapshot();
        for (int i = 0; i < INFO_LINES; i++) infoCache[i][0] = '\0';
        lastAnimMs = lastInfoMs = 0;
        switch (screenMode) {
            case SCREEN_IDLE: paintIdle(); break;
            case SCREEN_SETUP: paintSetup(); break;
            case SCREEN_COMPLETE: paintComplete(); break;
            default: gfx->fillScreen(C_BLACK); break;
        }
    }
    switch (screenMode) {
        case SCREEN_IDLE: tickIdle(now); break;
        case SCREEN_SETUP: tickSetup(now); break;
        case SCREEN_COMPLETE: tickComplete(now); break;
        default: tickTrek(now); break;
    }
}

// ---------------------------------------------------------------- BLE

// Roster notification, v4:
//   [4][flags][trailIdx][pollS][activeTrailId:u32][trekNo:u16][trekSeconds:u32][count]
//   flags: bit0 trek running, bit1 SD mounted, bit2 handing the trail out,
//   bit3 paused. trekSeconds is time on the trail with pauses left out, so
//   the phone's clock stops when the Guide's does.
//   then 17 bytes per node:
//   [id][flags][batt][rssi][age:u16][lat:i32][lon:i32][speedT][wantSpeedT][walk]
//   node flags bit7 = silent alarm; walk bit2 = told help is coming
// Binary rather than JSON to keep the whole trek inside one notification. Note
// that a full roster is 15 + 17*7 = 134 bytes, so the phone has to negotiate the
// MTU up from its 23-byte default before more than one node fits.
constexpr size_t ROSTER_HEADER = 15;
constexpr size_t ROSTER_ENTRY = 17;

void notifyRoster(bool force) {
    if (!phoneConnected || chRoster == nullptr) return;
    uint32_t now = millis();
    if (!force && (now - lastRosterNotifyMs) < ROSTER_NOTIFY_MS) return;
    lastRosterNotifyMs = now;

    uint8_t buf[ROSTER_HEADER + ROSTER_ENTRY * ROSTER_MAX];
    size_t i = 0;
    buf[i++] = 0x04;
    // bit0 trek running, bit1 SD mounted, bit2 handing the trail out. The phone
    // needs the SD bit so it can say "this Guide has no card" instead of
    // offering a download that fails.
    buf[i++] = (trekRunning ? 0x01 : 0x00) | (sdReady ? 0x02 : 0x00) |
               (distributing ? 0x04 : 0x00) | (trekRunning && trekPaused ? 0x08 : 0x00);
    buf[i++] = trailIndex;
    buf[i++] = (uint8_t)(pollIntervalMs / 1000);
    memcpy(buf + i, &currentTrailId, 4); i += 4;
    memcpy(buf + i, &trekNo, 2); i += 2;
    uint32_t trekS = trekRunning ? trekElapsedMs() / 1000 : 0;
    memcpy(buf + i, &trekS, 4); i += 4;
    size_t countIdx = i++;
    uint8_t count = 0;

    for (uint8_t id = 1; id < ROSTER_MAX; id++) {
        NodeState& n = roster[id];
        if (!n.valid && !n.expected) continue;
        uint32_t ageS = n.valid ? (now - n.lastSeenMs) / 1000 : 0;
        uint8_t flags = 0;
        if (n.outOfPath) flags |= 0x01;
        if (n.sos) flags |= 0x02;
        if (n.valid && ageS > 30) flags |= 0x04;
        if (id == GUIDE_ID) flags |= 0x08;
        if (n.expected) flags |= 0x10;
        if (!n.valid) flags |= 0x20; // on the list, never reported in
        if (n.valid && n.trailId == currentTrailId) flags |= 0x40; // holds the Guide's trail
        if (n.silent) flags |= 0x80; // heard nothing for several polls

        int32_t lat = (int32_t)llround(n.lat * 1e6);
        int32_t lon = (int32_t)llround(n.lon * 1e6);
        uint16_t age16 = ageS > 65535 ? 65535 : (uint16_t)ageS;

        buf[i++] = id;
        buf[i++] = flags;
        buf[i++] = n.battery;
        buf[i++] = (uint8_t)n.rssi;
        memcpy(buf + i, &age16, 2); i += 2;
        memcpy(buf + i, &lat, 4); i += 4;
        memcpy(buf + i, &lon, 4); i += 4;
        buf[i++] = n.speedT;
        buf[i++] = n.wantSpeedT ? n.wantSpeedT : groupSpeedT;
        buf[i++] = n.walk | (n.helpComing ? 0x04 : 0x00);
        count++;
    }
    buf[countIdx] = count;

    chRoster->setValue(buf, i);
    chRoster->notify();
}

// A request the Guide cannot satisfy still has to be answered. Returning
// silently left the phone showing a progress bar for a download that was never
// going to arrive, which is the worst of both worlds.
void sendLogEnd() {
    if (chLog == nullptr) return;
    uint8_t end = LOG_END;
    chLog->setValue(&end, 1);
    chLog->notify();
}

void stopLogStream() {
    if (logStreaming) logStream.close();
    logStreaming = false;
    flushHeldRows();
}

void startLogStream(uint16_t no) {
    if (!phoneConnected || chLog == nullptr) return;
    stopLogStream();
    logListing = false;
    if (!sdReady) {
        Serial.println("[ble] log requested but the SD card is not mounted");
        sendLogEnd();
        return;
    }
    char path[32];
    trekLogPath(no, path, sizeof(path));
    uint8_t begin[7] = {LOG_BEGIN};
    memcpy(begin + 1, &no, 2);
    logStream = SD_MMC.open(path, FILE_READ);
    uint32_t size = logStream ? (uint32_t)logStream.size() : 0;
    memcpy(begin + 3, &size, 4);
    chLog->setValue(begin, sizeof(begin));
    chLog->notify();
    if (!logStream) {
        Serial.printf("[ble] %s requested, not on the card\n", path);
        sendLogEnd();
        return;
    }
    logStreaming = true;
    logStreamNo = no;
    lastLogChunkMs = millis();
    Serial.printf("[ble] streaming %s, %u bytes\n", path, (unsigned)size);
}

// Reads the first line of every trek file, newest first, into logList.
void startLogListing() {
    if (!phoneConnected || chLog == nullptr) return;
    stopLogStream();
    logListCount = 0;
    logListPos = 0;
    logListing = true;
    if (!sdReady) return; // still answered: an empty list and LIST_END

    File dir = SD_MMC.open(TREKS_DIR);
    if (!dir) return;
    for (File f = dir.openNextFile(); f; f = dir.openNextFile()) {
        int no = trekNoFromName(f.name());
        if (no < 0) continue;
        LogListEntry e{};
        e.no = (uint16_t)no;
        e.size = (uint32_t)f.size();
        String first = f.readStringUntil('\n');
        unsigned n;
        unsigned long unix = 0, startMs = 0, id = 0;
        char name[TRAIL_NAME_MAX + 1] = "";
        sscanf(first.c_str(), "#trek,%u,%lu,%lu,%lx,%20[^\n\r]", &n, &unix, &startMs, &id, name);
        e.unix = unix;
        e.trailId = id;
        strncpy(e.name, name, TRAIL_NAME_MAX);

        // Keep the newest LOG_LIST_MAX: replace the oldest held if full.
        if (logListCount < LOG_LIST_MAX) {
            logList[logListCount++] = e;
        } else {
            size_t oldest = 0;
            for (size_t i = 1; i < logListCount; i++) {
                if (logList[i].no < logList[oldest].no) oldest = i;
            }
            if (e.no > logList[oldest].no) logList[oldest] = e;
        }
    }
    dir.close();
    // Newest first, which is how the phone shows them.
    for (size_t i = 1; i < logListCount; i++) {
        LogListEntry k = logList[i];
        size_t j = i;
        while (j > 0 && logList[j - 1].no < k.no) { logList[j] = logList[j - 1]; j--; }
        logList[j] = k;
    }
    Serial.printf("[ble] listing %u log files\n", (unsigned)logListCount);
}

// Deletes one trek's file, or every file. The running trek's file is never
// touched: the command is refused outright while a trek runs.
void deleteLogs(uint16_t no) {
    if (!sdReady) return;
    char path[32];
    if (no != ALL_LOGS) {
        trekLogPath(no, path, sizeof(path));
        bool ok = SD_MMC.remove(path);
        Serial.printf("[sd] delete %s: %s\n", path, ok ? "done" : "not found");
        return;
    }
    // Collected first: removing entries while walking the directory skips some.
    static uint16_t nos[256];
    size_t count = 0;
    File dir = SD_MMC.open(TREKS_DIR);
    if (dir) {
        for (File f = dir.openNextFile(); f && count < 256; f = dir.openNextFile()) {
            int n = trekNoFromName(f.name());
            if (n >= 0) nos[count++] = (uint16_t)n;
        }
        dir.close();
    }
    for (size_t i = 0; i < count; i++) {
        trekLogPath(nos[i], path, sizeof(path));
        SD_MMC.remove(path);
    }
    SD_MMC.remove(LEGACY_LOG_PATH);
    loggedRows = 0;
    Serial.printf("[sd] card cleared: %u trek files deleted\n", (unsigned)count);
}

// One notification per pass rather than blocking the loop for the whole
// file, so the mesh keeps running while the phone downloads.
void tickLogStream() {
    if ((!logStreaming && !logListing) || chLog == nullptr) return;
    uint32_t now = millis();
    if (now - lastLogChunkMs < LOG_CHUNK_GAP_MS) return;
    lastLogChunkMs = now;

    if (!phoneConnected) {
        stopLogStream();
        logListing = false;
        return;
    }

    uint8_t buf[1 + LOG_CHUNK_BYTES];

    if (logListing) {
        if (logListPos < logListCount) {
            const LogListEntry& e = logList[logListPos++];
            size_t i = 0;
            buf[i++] = LOG_LIST_ENTRY;
            memcpy(buf + i, &e.no, 2); i += 2;
            memcpy(buf + i, &e.size, 4); i += 4;
            memcpy(buf + i, &e.unix, 4); i += 4;
            memcpy(buf + i, &e.trailId, 4); i += 4;
            buf[i++] = (trekRunning && e.no == trekNo) ? 0x01 : 0x00;
            uint8_t nameLen = (uint8_t)strnlen(e.name, TRAIL_NAME_MAX);
            buf[i++] = nameLen;
            memcpy(buf + i, e.name, nameLen); i += nameLen;
            chLog->setValue(buf, i);
            chLog->notify();
            return;
        }
        uint32_t usedKb = sdReady ? (uint32_t)(SD_MMC.usedBytes() / 1024) : 0;
        uint32_t totalKb = sdReady ? (uint32_t)(SD_MMC.totalBytes() / 1024) : 0;
        buf[0] = LOG_LIST_END;
        memcpy(buf + 1, &usedKb, 4);
        memcpy(buf + 5, &totalKb, 4);
        chLog->setValue(buf, 9);
        chLog->notify();
        logListing = false;
        return;
    }

    buf[0] = LOG_CHUNK;
    int n = logStream.read(buf + 1, LOG_CHUNK_BYTES);
    if (n > 0) {
        chLog->setValue(buf, n + 1);
        chLog->notify();
        return;
    }

    sendLogEnd();
    stopLogStream();
    Serial.println("[ble] log stream done");
}

// The mesh's own numbers, for the phone. Relays, suppressed duplicates and
// dropped frames are the evidence that this is a mesh rather than four nodes
// shouting at one box, and until now they only existed in the serial log.
// Version 2 adds what the radio costs: how long a POLL and a STATUS each
// occupy the air, and which transport is actually running. The app needs these
// to work out the shortest poll interval it can honestly offer -- on ESP-NOW a
// packet is gone in about a millisecond, but on LoRa at long range a single
// poll round is seconds, and a 2-second setting would quietly miss most of its
// polls. Asking the radio means the answer stays right when the radio changes.
void sendMeshStats() {
    if (!phoneConnected || chLog == nullptr) return;
    const uint8_t pollWire = (uint8_t)(LINK_HDR + HEADER_LEN + 6);
    const uint8_t statusWire = (uint8_t)(LINK_HDR + HEADER_LEN + 20);
    uint32_t v[14] = {
        stats.rx,       stats.delivered,  stats.duplicates, stats.relayed,
        stats.tx,       stats.txFail,     stats.queueDrops, stats.malformed,
        stats.pollsSent, loggedRows,      millis() / 1000,  ESP.getFreeHeap() / 1024,
        radio.airtimeUs(pollWire),        radio.airtimeUs(statusWire),
    };
    const char* rn = radio.name();
    size_t nameLen = strlen(rn);
    if (nameLen > 15) nameLen = 15;

    uint8_t buf[2 + sizeof(v) + 16];
    buf[0] = MESH_STATS;
    buf[1] = 0x02;
    memcpy(buf + 2, v, sizeof(v));
    memcpy(buf + 2 + sizeof(v), rn, nameLen);
    buf[2 + sizeof(v) + nameLen] = 0;
    chLog->setValue(buf, 2 + sizeof(v) + nameLen + 1);
    chLog->notify();
}

// Changing the trail or the roster mid-trek would silently move the corridor
// under everyone, or drop a hiker from the headcount, so both are refused
// until the trek is ended. The app greys these out too; this is the backstop.
bool lockedDuringTrek(uint8_t cmd) {
    return cmd == CMD_SET_TRAIL || cmd == CMD_SET_ENROLL || cmd == CMD_TRAIL_BEGIN ||
           cmd == CMD_TRAIL_DATA || cmd == CMD_TRAIL_COMMIT || cmd == CMD_DELETE_LOG;
}

void captureTrekResult() {
    lastTrek = TrekResult();
    lastTrek.no = trekNo;
    lastTrek.durationS = trekElapsedMs() / 1000;
    lastTrek.sos = trekSosCount;
    lastTrek.offTrail = trekOffTrailCount;
    strncpy(lastTrek.trail, activeTrail().name, TRAIL_NAME_MAX);
    uint32_t now = millis();
    for (uint8_t id = 1; id < ROSTER_MAX; id++) {
        if (id == GUIDE_ID) continue;
        const NodeState& n = roster[id];
        if (!n.valid || now - n.lastSeenMs > STALE_MS) continue;
        lastTrek.hikers++;
        if (n.walk & 0x02) lastTrek.finished++;
    }
}

void logTrekMarker(const char* event) {
    char idHex[9];
    snprintf(idHex, sizeof(idHex), "%08lX", (unsigned long)currentTrailId);
    GeoPoint p = walker.position();
    logEvent(event, GUIDE_ID, 0, p.lat, p.lon, idHex, 0, 0);
}

void applyPhoneCommand(const uint8_t* d, size_t len) {
    if (len < 1) return;
    uint8_t payload[8];

    // Anything that changes the setup ends the "trek complete" screen: the
    // leader has moved on to the next one.
    if (d[0] == CMD_SET_TRAIL || d[0] == CMD_SET_ENROLL || d[0] == CMD_SET_SPEED ||
        d[0] == CMD_SET_INTERVAL || d[0] == CMD_TRAIL_BEGIN || d[0] == CMD_TREK_START) {
        showComplete = false;
    }

    if (trekRunning && lockedDuringTrek(d[0])) {
        Serial.printf("[ble] command 0x%02X refused: the trail and roster are locked "
                      "while a trek is running\n", d[0]);
        notifyRoster(true);
        return;
    }

    switch (d[0]) {
        case CMD_SET_TRAIL:
            if (len < 2) return;
            loadTrail(d[1], true);
            prefs.putUChar("trail", trailIndex);
            payload[0] = static_cast<uint8_t>(ConfigType::SET_TRAIL);
            payload[1] = trailIndex;
            sendConfigFrame(BROADCAST_ID, payload, 2);
            break;

        case CMD_TREK_START:
            // A second press must not send everyone back to the trailhead.
            if (trekRunning) break;
            trekRunning = true;
            trekNo++;
            if (trekNo == 0 || trekNo == ALL_LOGS) trekNo = 1; // 0 means "no trek yet" to a node
            prefs.putUShort("trekNo", trekNo);
            trekStartUnix = 0;
            if (len >= 5) memcpy(&trekStartUnix, d + 1, 4);
            trekStartMs = millis();
            trekPaused = false;
            pausedTotalMs = 0;
            trekSosCount = trekOffTrailCount = 0;
            // Everyone, leader included, lines up at the trailhead; the poll
            // that follows half a second later tells them to set off.
            loadTrail(trailIndex, false);
            nextPollAt = millis() + 500;
            payload[0] = static_cast<uint8_t>(ConfigType::SET_TRAIL);
            payload[1] = trailIndex;
            sendConfigFrame(BROADCAST_ID, payload, 2);
            openTrekFile();
            logTrekMarker("TREK_START");
            Serial.println("[trek] started");
            break;

        case CMD_TREK_STOP:
            if (!trekRunning) break;
            // Written while the trek is still running, so it lands in the
            // trek's own file rather than being dropped as an idle row.
            logTrekMarker("TREK_END");
            captureTrekResult();
            if (trekPaused) pausedTotalMs += millis() - pauseStartedMs;
            trekPaused = false;
            trekRunning = false;
            walker.setPaused(true);
            // Tell the nodes now rather than at the next idle poll.
            nextPollAt = millis() + 300;
            showComplete = true;
            completeUntilMs = millis() + COMPLETE_SCREEN_MS;
            Serial.println("[trek] ended");
            break;

        case CMD_TREK_PAUSE: {
            if (!trekRunning || len < 2) break;
            bool pause = d[1] != 0;
            if (pause == trekPaused) break;
            if (pause) {
                pauseStartedMs = millis();
            } else {
                pausedTotalMs += millis() - pauseStartedMs;
            }
            trekPaused = pause;
            walker.setPaused(pause);
            nextPollAt = millis() + 300; // tell the nodes now
            logTrekMarker(pause ? "TREK_PAUSE" : "TREK_RESUME");
            Serial.println(pause ? "[trek] paused: everyone stands still" : "[trek] resumed");
            break;
        }

        case CMD_HELP_COMING: {
            if (len < 3) return;
            uint8_t p[2] = {static_cast<uint8_t>(ConfigType::HELP_COMING), d[2]};
            sendConfigFrame(d[1], p, 2);
            if (d[1] >= 1 && d[1] < ROSTER_MAX) {
                logEvent(d[2] ? "HELP_COMING" : "HELP_WITHDRAWN", d[1], 0, roster[d[1]].lat,
                         roster[d[1]].lon, "SOS", roster[d[1]].battery, roster[d[1]].rssi);
            }
            Serial.printf("[sos] told node 0x%02X that help %s\n", d[1],
                          d[2] ? "is on the way" : "is no longer coming");
            break;
        }

        case CMD_GET_STATS:
            sendMeshStats();
            break;

        case CMD_SET_DRIFT: {
            if (len < 4) return;
            int16_t metres;
            memcpy(&metres, d + 2, 2);
            payload[0] = static_cast<uint8_t>(ConfigType::SET_DRIFT);
            memcpy(payload + 1, &metres, 2);
            sendConfigFrame(d[1], payload, 3);
            Serial.printf("[ble] told node 0x%02X to drift %d m\n", d[1], metres);
            break;
        }

        case CMD_SET_INTERVAL: {
            if (len < 3) return;
            uint16_t secs;
            memcpy(&secs, d + 1, 2);
            if (secs >= 2) pollIntervalMs = (uint32_t)secs * 1000;
            break;
        }

        case CMD_CLEAR_SOS:
            for (uint8_t i = 1; i < ROSTER_MAX; i++) roster[i].sos = false;
            Serial.println("[ble] SOS dismissed from phone");
            break;

        case CMD_REQUEST_LOG: {
            // No number (an older app): the latest trek.
            uint16_t no = trekNo;
            if (len >= 3) memcpy(&no, d + 1, 2);
            startLogStream(no);
            break;
        }

        case CMD_LIST_LOGS:
            startLogListing();
            break;

        case CMD_DELETE_LOG: {
            if (len < 3) return;
            uint16_t no;
            memcpy(&no, d + 1, 2);
            deleteLogs(no);
            break;
        }

        case CMD_SET_ENROLL:
            setEnrollment(d + 1, len - 1);
            break;

        case CMD_SET_SPEED: {
            if (len < 3) return;
            payload[0] = static_cast<uint8_t>(ConfigType::SET_SPEED);
            payload[1] = d[2];
            // Remember what was asked for: this frame may never arrive, and
            // the node's next STATUS is checked against it (rosterUpdate).
            if (d[1] == 0xFF) {
                groupSpeedT = d[2];
                for (uint8_t id = 1; id < ROSTER_MAX; id++) {
                    roster[id].wantSpeedT = d[2];
                    roster[id].lastSpeedSendMs = millis();
                }
                sendConfigFrame(BROADCAST_ID, payload, 2);
            } else if (d[1] >= 1 && d[1] < ROSTER_MAX) {
                roster[d[1]].wantSpeedT = d[2];
                roster[d[1]].lastSpeedSendMs = millis();
                if (d[1] != GUIDE_ID) sendConfigFrame(d[1], payload, 2);
            }
            if (d[1] == 0xFF || d[1] == GUIDE_ID) {
                walkSpeedMps = d[2] / 10.0f;
                walker.setSpeed(walkSpeedMps);
            }
            Serial.printf("[ble] speed -> %.1f m/s for 0x%02X\n", d[2] / 10.0f, d[1]);
            break;
        }

        case CMD_TRAIL_BEGIN: {
            if (len < 16) return;
            uint32_t id;
            uint16_t count;
            int32_t lat7, lon7;
            memcpy(&id, d + 1, 4);
            memcpy(&count, d + 5, 2);
            memcpy(&lat7, d + 7, 4);
            memcpy(&lon7, d + 11, 4);
            size_t nameLen = d[15];
            if (nameLen > TRAIL_NAME_MAX) nameLen = TRAIL_NAME_MAX;
            if (16 + nameLen > len) nameLen = len - 16;
            memcpy(uploadName, d + 16, nameLen);
            uploadName[nameLen] = '\0';
            // A new upload always starts clean, even a retry of the same trail.
            uploadAsm.reset();
            uploadAsm.begin(id, count, lat7, lon7);
            Serial.printf("[ble] receiving trail '%s' %08lX, %u points\n", uploadName,
                          (unsigned long)id, count);
            break;
        }

        case CMD_TRAIL_DATA: {
            if (len < 8) return;
            uint32_t id;
            uint16_t start;
            memcpy(&id, d + 1, 4);
            memcpy(&start, d + 5, 2);
            uint8_t n = d[7];
            if (8 + (size_t)n * 4 > len) return;
            uploadAsm.addPoints(id, start, n, d + 8);
            break;
        }

        case CMD_TRAIL_COMMIT: {
            if (len < 5) return;
            uint32_t id;
            memcpy(&id, d + 1, 4);
            if (uploadAsm.id() != id || !uploadAsm.verified()) {
                // Nothing changes. The phone sees the old id in the next roster
                // and reports the upload as refused.
                Serial.printf("[ble] trail %08lX REFUSED: %u/%u points, %s\n", (unsigned long)id,
                              uploadAsm.received(), uploadAsm.expected(),
                              uploadAsm.complete() ? "CRC mismatch" : "incomplete");
                uploadAsm.reset();
                break;
            }
            Serial.printf("[ble] trail %08lX verified, handing it to the nodes\n", (unsigned long)id);
            adoptUploadedTrail(uploadAsm.trail(), uploadName);
            uploadAsm.reset();
            break;
        }

        default:
            break;
    }
    notifyRoster(true);
}

// Reading the config characteristic returns the trail list, so the app renders
// whatever this firmware actually has rather than hardcoding names and indices.
// [ver][count] then per trail: [index][lengthMetres:2][nameLen][name]
// The uploaded trail, if any, is listed too, under index 0xFE -- so a second
// phone that connects later still sees its name.
void buildTrailInfo() {
    size_t i = 0;
    trailInfoBuf[i++] = 0x01;
    size_t countIdx = i++;
    uint8_t count = 0;

    auto add = [&](uint8_t index, const Trail& tr) {
        if (i + 4 + TRAIL_NAME_MAX > sizeof(trailInfoBuf)) return;
        uint16_t lenM = (uint16_t)trailLengthMeters(tr);
        uint8_t nameLen = (uint8_t)strnlen(tr.name, TRAIL_NAME_MAX);
        trailInfoBuf[i++] = index;
        memcpy(trailInfoBuf + i, &lenM, 2); i += 2;
        trailInfoBuf[i++] = nameLen;
        memcpy(trailInfoBuf + i, tr.name, nameLen); i += nameLen;
        count++;
    };

    for (size_t t = 0; t < trails::COUNT; t++) add((uint8_t)t, trails::ALL[t]);
    if (haveUploaded) add(UPLOADED_TRAIL_INDEX, uploadedTrail);

    trailInfoBuf[countIdx] = count;
    trailInfoLen = i;
}

void publishTrailInfo() {
    if (chConfig) chConfig->setValue(trailInfoBuf, trailInfoLen);
}

class ConfigCallbacks : public NimBLECharacteristicCallbacks {
    void onWrite(NimBLECharacteristic* c, NimBLEConnInfo& info) override {
        std::string v = c->getValue();
        PhoneCmd cmd;
        cmd.len = v.size() < PHONE_CMD_MAX ? v.size() : PHONE_CMD_MAX;
        memcpy(cmd.data, v.data(), cmd.len);
        // Wait rather than drop when the loop is behind. The phone does not
        // send its next write until this one is answered, so blocking here is
        // what paces a trail upload to the speed the loop can take it.
        if (xQueueSend(phoneQueue, &cmd, pdMS_TO_TICKS(250)) != pdTRUE) {
            Serial.println("[ble] command queue full, a phone write was dropped");
        }
    }
};

// Runs on the loop task: the only place phone commands touch mesh state.
void drainPhoneCommands() {
    static PhoneCmd cmd; // 250 bytes: kept off the loop stack
    bool any = false;
    while (xQueueReceive(phoneQueue, &cmd, 0) == pdTRUE) {
        applyPhoneCommand(cmd.data, cmd.len);
        any = true;
    }
    // A write leaves the command sitting in the characteristic; put the trail
    // list back so the next read still returns what the app expects.
    if (any) publishTrailInfo();
}

class ServerCallbacks : public NimBLEServerCallbacks {
    void onConnect(NimBLEServer* s, NimBLEConnInfo& info) override {
        phoneConnected = true;
        Serial.printf("[ble] phone connected: %s\n", info.getAddress().toString().c_str());
        notifyRoster(true);
    }
    void onDisconnect(NimBLEServer* s, NimBLEConnInfo& info, int reason) override {
        // The loop notices and closes any stream (tickLogStream): the file is
        // loop-task state, and this runs on the BLE host task.
        phoneConnected = false;
        Serial.printf("[ble] phone disconnected (reason %d), advertising again\n", reason);
        NimBLEDevice::startAdvertising();
    }
};

void initBle() {
    // Classic BT is unused; handing its memory back leaves more for the app.
    esp_bt_controller_mem_release(ESP_BT_MODE_CLASSIC_BT);

    NimBLEDevice::init(BLE_NAME);
    bleServer = NimBLEDevice::createServer();
    bleServer->setCallbacks(new ServerCallbacks());

    NimBLEService* svc = bleServer->createService(BLE_SERVICE_UUID);

    chConfig = svc->createCharacteristic(BLE_CONFIG_UUID,
                                         NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::READ);
    chConfig->setCallbacks(new ConfigCallbacks());
    buildTrailInfo();
    publishTrailInfo();

    chRoster = svc->createCharacteristic(BLE_ROSTER_UUID,
                                         NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::NOTIFY);
    chLog = svc->createCharacteristic(BLE_LOG_UUID,
                                      NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::NOTIFY);

    svc->start();

    NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();
    adv->addServiceUUID(BLE_SERVICE_UUID);
    adv->enableScanResponse(true);
    adv->setName(BLE_NAME);
    NimBLEDevice::startAdvertising();

    Serial.printf("[ble] advertising as '%s'\n", BLE_NAME);
}

// ---------------------------------------------------------------- protocol

void loadTrail(uint8_t index, bool announce) {
    if (index == UPLOADED_TRAIL_INDEX) {
        if (!haveUploaded) {
            Serial.println("[trail] no uploaded trail held, keeping the current one");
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
    // The leader starts at the trailhead with everyone else and, like them,
    // only walks while a trek is running.
    walker.begin(t, 0.0, walkSpeedMps, millis());
    walker.setPingPong(false);
    walker.setPaused(!trekRunning || trekPaused);
    corridor = CorridorTracker();
    wasOutOfPath = false;
    // Restart the carousel from BEGIN: any pass in flight was for the old trail.
    carouselPos = -1;
    if (announce) {
        Serial.printf("[trail] '%s' id %08lX, %u points, %.0f m\n", t.name,
                      (unsigned long)currentTrailId, (unsigned)t.count, trailLengthMeters(t));
    }
}

// Switches to a trail the phone uploaded, after its CRC has been checked.
void adoptUploadedTrail(const PackedTrail& p, const char* name) {
    uploadedPacked = p;
    uploadedTrail.count = uploadedPacked.unpack(uploadedPts, MAX_TRAIL_POINTS);
    strncpy(uploadedName, name[0] ? name : "Uploaded", TRAIL_NAME_MAX);
    uploadedName[TRAIL_NAME_MAX] = '\0';
    haveUploaded = true;

    prefs.putBytes("utrail", &uploadedPacked, sizeof(uploadedPacked));
    prefs.putUInt("utrailId", uploadedPacked.id());
    prefs.putString("utrailName", uploadedName);

    loadTrail(UPLOADED_TRAIL_INDEX, true);
    prefs.putUChar("trail", trailIndex);
    buildTrailInfo(); // so the list the phone reads includes it

    char idHex[9];
    snprintf(idHex, sizeof(idHex), "%08lX", (unsigned long)currentTrailId);
    GeoPoint start = uploadedPts[0];
    logEvent("TRAIL", GUIDE_ID, 0, start.lat, start.lon, idHex, 0, 0);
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
    String name = prefs.getString("utrailName", "Uploaded");
    strncpy(uploadedName, name.c_str(), TRAIL_NAME_MAX);
    uploadedName[TRAIL_NAME_MAX] = '\0';
    haveUploaded = true;
    Serial.printf("[trail] uploaded trail '%s' %08lX restored from flash\n", uploadedName,
                  (unsigned long)uploadedPacked.id());
}

// Hands the Guide's trail to every node that does not have it yet.
//
// A carousel rather than per-node acknowledgements: BEGIN, every chunk, BEGIN
// again, until each node's STATUS reports the trail's id. Repetition is the
// retransmission, which is what lets it work through relays with no return
// path per chunk. A node that has gone quiet stops counting -- it still shows
// as not holding the trail, but the Guide stops transmitting at nobody, and
// resumes the moment it is heard again.
void tickTrailDistribution() {
    uint32_t now = millis();
    bool pending = false;
    for (uint8_t id = 1; id < ROSTER_MAX; id++) {
        if (id == GUIDE_ID) continue;
        const NodeState& n = roster[id];
        if (n.valid && n.trailId != currentTrailId && now - n.lastSeenMs <= STALE_MS) {
            pending = true;
            break;
        }
    }
    distributing = pending && trailIndex == UPLOADED_TRAIL_INDEX;
    if (!pending) {
        carouselPos = -1;
        return;
    }

    uint8_t p[MAX_PAYLOAD_LEN];

    if (trailIndex != UPLOADED_TRAIL_INDEX) {
        // A node on the wrong compiled trail only needs the index again.
        if ((int32_t)(now - nextResyncAt) < 0) return;
        nextResyncAt = now + COMPILED_RESYNC_MS;
        p[0] = static_cast<uint8_t>(ConfigType::SET_TRAIL);
        p[1] = trailIndex;
        sendConfigFrame(BROADCAST_ID, p, 2);
        return;
    }

    if ((int32_t)(now - nextCarouselAt) < 0) return;
    if (txQueue.size() > PriorityQueue::CAPACITY / 2) return;
    nextCarouselAt = now + CAROUSEL_GAP_MS;

    const PackedTrail& t = uploadedPacked;
    uint32_t id = currentTrailId;
    memcpy(p + 1, &id, 4);

    if (carouselPos < 0) {
        p[0] = static_cast<uint8_t>(ConfigType::TRAIL_BEGIN);
        memcpy(p + 5, &t.count, 2);
        memcpy(p + 7, &t.originLat7, 4);
        memcpy(p + 11, &t.originLon7, 4);
        sendConfigFrame(BROADCAST_ID, p, 15);
        carouselPos = 0;
        return;
    }

    uint16_t start = (uint16_t)carouselPos * TRAIL_POINTS_PER_CHUNK;
    uint8_t n = TRAIL_POINTS_PER_CHUNK;
    if (start + n > t.count) n = t.count - start;
    p[0] = static_cast<uint8_t>(ConfigType::TRAIL_CHUNK);
    memcpy(p + 5, &start, 2);
    p[7] = n;
    // ESP32 is little-endian, so the in-memory int16 pairs already are the
    // wire format TrailAssembler::addPoints reads.
    memcpy(p + 8, t.xy[start], n * 4);
    sendConfigFrame(BROADCAST_ID, p, 8 + n * 4);

    carouselPos++;
    if ((uint32_t)carouselPos * TRAIL_POINTS_PER_CHUNK >= t.count) carouselPos = -1;
}

void handleRx(const RxItem& it) {
    Frame f;
    if (!wireDecode(it.data, it.len, f, nullptr)) {
        stats.malformed++;
        return;
    }
    if (f.srcId == GUIDE_ID) return; // our own frame relayed back

    stats.rx++;
    if (it.snr == RadioRx::SNR_NONE) {
        Serial.printf("[rx] %-7s src=0x%02X dst=0x%02X seq=%u ttl=%u rssi=%d dBm\n",
                      msgName(f.msgType), f.srcId, f.destId, f.seq, f.ttl, it.rssi);
    } else {
        Serial.printf("[rx] %-7s src=0x%02X dst=0x%02X seq=%u ttl=%u rssi=%d dBm snr=%d dB\n",
                      msgName(f.msgType), f.srcId, f.destId, f.seq, f.ttl, it.rssi, it.snr);
    }

    if (dedup.isDuplicate(f.srcId, f.seq, millis())) {
        stats.duplicates++;
        Serial.println("     duplicate -> dropped");
        return;
    }

    bool forMe = (f.destId == GUIDE_ID) || (f.destId == BROADCAST_ID);
    if (forMe) {
        stats.delivered++;
        rosterUpdate(f.srcId, f, it.rssi);

        uint8_t payload[8];
        switch (f.msgType) {
            case MsgType::STATUS:
                originate(MsgType::ACK, f.srcId, 3, payload, buildAck(payload, f.srcId, f.seq));
                break;
            case MsgType::SOS:
                originate(MsgType::SOS_ACK, f.srcId, 8, payload, buildAck(payload, f.srcId, f.seq));
                Serial.printf("     *** SOS FROM NODE 0x%02X -- acknowledging ***\n", f.srcId);
                logEvent("SOS_ACK", f.srcId, f.seq, 0.0, 0.0, "ACK", 0, 0);
                break;
            default:
                break;
        }
        notifyRoster(true);
    }

    if (f.destId != GUIDE_ID && f.ttl > 1) {
        Frame r = f;
        r.ttl--;
        if (txQueue.push(r)) {
            stats.relayed++;
            scheduleJitter(f.msgType == MsgType::SOS);
        } else {
            stats.queueDrops++;
        }
    }
}

void pumpTx() {
    if ((int32_t)(millis() - nextTxAt) < 0) return;
    Frame f;
    if (!txQueue.pop(f)) return;

    if (sendFrame(f)) {
        stats.tx++;
        Serial.printf("[tx] %-7s dst=0x%02X seq=%u ttl=%u\n", msgName(f.msgType), f.destId, f.seq, f.ttl);
    } else {
        stats.txFail++;
    }
    nextTxAt = millis() + random(50, 300);
}

void tickPollScheduler() {
    if ((int32_t)(millis() - nextPollAt) < 0) return;
    // Idle polling is slower on purpose: it keeps the roster honest at the
    // trailhead without spending trek battery on a group that is not moving.
    nextPollAt = millis() + (trekRunning ? pollIntervalMs : IDLE_POLL_MS);
    uint8_t payload[8];
    originate(MsgType::POLL, BROADCAST_ID, 4, payload, buildPoll(payload));
    stats.pollsSent++;
}

// Raises and clears the silence alarm. Clearing happens the moment anything
// is heard (rosterUpdate), so this only has to notice the going quiet.
void tickSilenceWatch() {
    uint32_t now = millis();
    uint32_t after = silentAfterMs();
    for (uint8_t id = 1; id < ROSTER_MAX; id++) {
        if (id == GUIDE_ID) continue;
        NodeState& n = roster[id];
        if (!n.valid || n.silent) continue;
        if (now - n.lastSeenMs <= after) continue;
        n.silent = true;
        Serial.printf("[silence] *** NOTHING HEARD FROM 0x%02X FOR %lus ***\n", id,
                      (unsigned long)((now - n.lastSeenMs) / 1000));
        logEvent("SILENT", id, 0, n.lat, n.lon, "SILENT", n.battery, n.rssi);
        notifyRoster(true);
    }
}

void tickWalker() {
    uint32_t now = millis();
    if (now - lastWalkMs < WALK_TICK_MS) return;
    lastWalkMs = now;

    walker.update(now);
    if (!fixGate.isTrustworthy(walker.fixQuality())) return;

    bool out = corridor.update(walker.position(), activeTrail());
    if (out == wasOutOfPath) return;

    wasOutOfPath = out;
    if (trekRunning && out) trekOffTrailCount++;
    GeoPoint p = walker.position();
    Serial.printf("[corridor] %s  %.0f m from trail\n",
                  out ? "*** OUT_PATH ***" : "back IN_PATH", corridor.lastDistanceM());
    logEvent("CORRIDOR", GUIDE_ID, 0, p.lat, p.lon, out ? "OUT_PATH" : "IN_PATH", 92, 0);
    notifyRoster(true);
}

// ---------------------------------------------------------------- serial

void printStats() {
    Serial.printf("[stats] rx=%lu delivered=%lu dup=%lu relayed=%lu tx=%lu txFail=%lu\n",
                  (unsigned long)stats.rx, (unsigned long)stats.delivered,
                  (unsigned long)stats.duplicates, (unsigned long)stats.relayed,
                  (unsigned long)stats.tx, (unsigned long)stats.txFail);
    Serial.printf("[stats] pollsSent=%lu queueDrops=%lu malformed=%lu logRows=%lu heap=%u psram=%u\n",
                  (unsigned long)stats.pollsSent, (unsigned long)stats.queueDrops,
                  (unsigned long)stats.malformed, (unsigned long)loggedRows,
                  (unsigned)ESP.getFreeHeap(), (unsigned)ESP.getFreePsram());
}

void printHelp() {
    Serial.println("[help] trek start | trek pause | trek resume | trek stop | interval N");
    Serial.println("[help] trail N     load trail N and broadcast it to every node");
    Serial.println("[help] drift N M   tell node N to walk M metres off the trail");
    Serial.println("[help] drift M     drift this Guide node itself");
    Serial.println("[help] speed M     set walking speed on every node  |  speed N M  just node N");
    Serial.println("[help] enroll 2 3 4  who is on this trek  |  enroll auto  take whoever reports");
    Serial.println("[help] log [N]    print trek N's file (default: the latest)  |  logclear  delete every file");
    Serial.println("[help] help N     tell node N that help is on the way");
    Serial.println("[help] roster | clearsos | pos | stats | cfg | help");
}

void printCfg() {
    Serial.printf("[cfg] GUIDE 0x01, channel %u, trek %s, poll %lus\n",
                  WIFI_CHANNEL, trekRunning ? "RUNNING" : "stopped",
                  (unsigned long)(pollIntervalMs / 1000));
    Serial.print("[cfg] trails:");
    for (size_t i = 0; i < trails::COUNT; i++) {
        Serial.printf(" %u=%s%s", (unsigned)i, trails::ALL[i].name, i == trailIndex ? "*" : "");
    }
    if (haveUploaded) {
        Serial.printf(" %u=%s(uploaded)%s", UPLOADED_TRAIL_INDEX, uploadedName,
                      trailIndex == UPLOADED_TRAIL_INDEX ? "*" : "");
    }
    Serial.printf("\n[cfg] active trail id %08lX%s\n", (unsigned long)currentTrailId,
                  distributing ? ", handing it out to the nodes" : "");
    Serial.printf("[cfg] SD %s, BLE %s\n", sdReady ? "ok" : "FAILED",
                  phoneConnected ? "phone connected" : "advertising");
}

void handleCommand(char* line) {
    int a, b, c, d;
    float fa;

    if (strcmp(line, "trek start") == 0) {
        uint8_t c = CMD_TREK_START;
        applyPhoneCommand(&c, 1);
    } else if (strcmp(line, "trek stop") == 0) {
        uint8_t c = CMD_TREK_STOP;
        applyPhoneCommand(&c, 1);
    } else if (strcmp(line, "trek pause") == 0 || strcmp(line, "trek resume") == 0) {
        uint8_t c[2] = {CMD_TREK_PAUSE, (uint8_t)(line[5] == 'p' ? 1 : 0)};
        applyPhoneCommand(c, 2);
    } else if (sscanf(line, "interval %d", &a) == 1 && a >= 2) {
        pollIntervalMs = (uint32_t)a * 1000;
        Serial.printf("[trek] polling every %ds\n", a);
    } else if (sscanf(line, "trail %d", &a) == 1) {
        uint8_t c[2] = {CMD_SET_TRAIL, (uint8_t)a};
        applyPhoneCommand(c, 2);
    } else if (sscanf(line, "drift %d %d", &a, &b) == 2) {
        int16_t m = (int16_t)b;
        uint8_t c[4] = {CMD_SET_DRIFT, (uint8_t)a, 0, 0};
        memcpy(c + 2, &m, 2);
        applyPhoneCommand(c, 4);
    } else if (sscanf(line, "drift %d", &a) == 1) {
        walker.setDriftTarget(a);
        Serial.printf("[drift] this node -> %d m\n", a);
    } else if (sscanf(line, "speed %d %f", &a, &fa) == 2) {
        uint8_t c[3] = {CMD_SET_SPEED, (uint8_t)a, (uint8_t)(fa * 10.0f)};
        applyPhoneCommand(c, 3);
    } else if (sscanf(line, "speed %f", &fa) == 1) {
        uint8_t c[3] = {CMD_SET_SPEED, 0xFF, (uint8_t)(fa * 10.0f)};
        applyPhoneCommand(c, 3);
    } else if (strcmp(line, "enroll auto") == 0) {
        setEnrollment(nullptr, 0);
    } else if (strncmp(line, "enroll", 6) == 0) {
        int n = sscanf(line, "enroll %d %d %d %d", &a, &b, &c, &d);
        uint8_t ids[4];
        uint8_t count = 0;
        int vals[4] = {a, b, c, d};
        for (int i = 0; i < n && i < 4; i++) {
            if (vals[i] >= 1 && vals[i] < ROSTER_MAX) ids[count++] = (uint8_t)vals[i];
        }
        setEnrollment(ids, count);
    } else if (sscanf(line, "help %d", &a) == 1) {
        uint8_t c[3] = {CMD_HELP_COMING, (uint8_t)a, 1};
        applyPhoneCommand(c, 3);
    } else if (strcmp(line, "roster") == 0) {
        printRoster();
    } else if (strcmp(line, "clearsos") == 0) {
        uint8_t c = CMD_CLEAR_SOS;
        applyPhoneCommand(&c, 1);
    } else if (strncmp(line, "log", 3) == 0 && strcmp(line, "logclear") != 0) {
        if (!sdReady) { Serial.println("[sd] not ready"); return; }
        int want = trekNo;
        sscanf(line, "log %d", &want);
        char path[32];
        trekLogPath((uint16_t)want, path, sizeof(path));
        File f = SD_MMC.open(path, FILE_READ);
        if (!f) { Serial.printf("[sd] %s not on the card\n", path); return; }
        Serial.printf("[sd] %s, %u bytes\n", path, (unsigned)f.size());
        int n = 0;
        while (f.available() && n < 25) { Serial.printf("  %s\n", f.readStringUntil('\n').c_str()); n++; }
        if (f.available()) Serial.println("  ...(truncated)");
        f.close();
    } else if (strcmp(line, "logclear") == 0) {
        if (trekRunning) { Serial.println("[sd] end the trek first"); return; }
        deleteLogs(ALL_LOGS);
    } else if (strcmp(line, "pos") == 0) {
        GeoPoint p = walker.position();
        Serial.printf("[pos] %.6f, %.6f  %s  %.0f m from trail\n", p.lat, p.lon,
                      corridor.isOutOfPath() ? "OUT_PATH" : "IN_PATH", corridor.lastDistanceM());
    } else if (strcmp(line, "stats") == 0) {
        printStats();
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
    Serial.println("\n[guide] boot");

    prefs.begin("mesh", false);
    trailIndex = prefs.getUChar("trail", 0);
    trekNo = prefs.getUShort("trekNo", 0);
    nextSeq = (uint16_t)(esp_random() & 0xFFFF);

    gfx->begin();
    gfx->invertDisplay(true);
    gfx->setRotation(1);
    gfx->fillScreen(C_BLACK);
    tftText("Guide Node", 6, 90, 3, C_WHITE, C_BLACK);
    tftText("starting...", 6, 120, 1, C_LGREY, C_BLACK);

    sdReady = initSd();
    restoreUploadedTrail();
    if (trailIndex == UPLOADED_TRAIL_INDEX && !haveUploaded) trailIndex = 0;
    loadTrail(trailIndex, true);

    rxQueue = xQueueCreate(16, sizeof(RxItem));
    // Before BLE starts: a phone can connect and write the moment it advertises.
    phoneQueue = xQueueCreate(16, sizeof(PhoneCmd));

    // BLE first, then ESP-NOW: the same order that worked on this board before.
    initBle();

    if (!radio.begin(onRadioRx)) {
        Serial.println("[guide] radio begin FAILED");
        while (true) delay(1000);
    }

    Serial.printf("[guide] MAC %s, heap %u, psram %u\n", WiFi.macAddress().c_str(),
                  (unsigned)ESP.getFreeHeap(), (unsigned)ESP.getFreePsram());
    printCfg();
    printHelp();
    screenPainted = false;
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
    while (xQueueReceive(rxQueue, &item, 0) == pdTRUE) handleRx(item);
    drainPhoneCommands();

    tickWalker();
    tickSilenceWatch();
    rosterUpdateSelf();
    tickPollScheduler();
    tickTrailDistribution();
    pumpTx();
    tickLogStream();
    notifyRoster(false);
    tickDisplay();
}
