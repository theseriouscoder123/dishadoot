#include <Arduino.h>
#include <Arduino_GFX_Library.h>
#include <SD_MMC.h>

using fs::File;

// Step 3: Guide Node (Freenove ESP32-S3) TFT + onboard SD, no LoRa/GPS needed.
//
// TFT: ILI9341 via Arduino_GFX (same stack as the GandalfGate project).
//      CS 21, DC 47, RST 14, MOSI 45, SCLK 46, VCC 3V3, GND, LED -> 3V3. MISO unused.
// SD:  onboard slot on SDMMC 1-bit (CLK 39, CMD 38, D0 40), separate from the TFT pins.
//
// Serial monitor @115200. Commands:
//   c = color test   o = orientation test   f = fill-speed test   m = roster mock-up
//   s = 30s stress test (roster redraw + SD append once per second)
//   r = rotate       d = dump log            x = delete log       i = info

#define TFT_CS    21
#define TFT_DC    47
#define TFT_RST   14
#define TFT_MOSI  45
#define TFT_CLK   46

constexpr int SD_CLK_PIN = 39;
constexpr int SD_CMD_PIN = 38;
constexpr int SD_D0_PIN = 40;
constexpr char LOG_PATH[] = "/tfttest.csv";

#define BLACK   0x0000
#define WHITE   0xFFFF
#define RED     0xF800
#define GREEN   0x07E0
#define BLUE    0x001F
#define YELLOW  0xFFE0
#define ORANGE  0xFD20
#define NAVY    0x000F
#define MAROON  0x7800
#define DGREY   0x2104
#define LGREY   0xC618

Arduino_ESP32SPI* bus = new Arduino_ESP32SPI(TFT_DC, TFT_CS, TFT_CLK, TFT_MOSI, GFX_NOT_DEFINED);
Arduino_ILI9341* gfx = new Arduino_ILI9341(bus, TFT_RST);

bool sdReady = false;
uint8_t rotation = 1;
uint32_t logSeq = 0;

struct NodeRow {
    uint8_t id;
    const char* state;
    uint8_t battery;
    uint16_t lastSeenS;
};

const NodeRow ROSTER[] = {
    {0x02, "IN_PATH", 87, 12},
    {0x03, "OUT_PATH", 64, 30},
    {0x04, "IN_PATH", 22, 5},
    {0x05, "SOS", 51, 2},
};
constexpr int ROSTER_COUNT = sizeof(ROSTER) / sizeof(ROSTER[0]);

bool initSd() {
    SD_MMC.setPins(SD_CLK_PIN, SD_CMD_PIN, SD_D0_PIN);
    if (!SD_MMC.begin("/sdcard", true)) {
        Serial.println("[guide-tft] SD: mount FAILED (check card is FAT32 and board pinout)");
        return false;
    }
    if (SD_MMC.cardType() == CARD_NONE) {
        Serial.println("[guide-tft] SD: no card detected");
        return false;
    }
    Serial.printf("[guide-tft] SD: mounted, %llu MB\n", SD_MMC.cardSize() / (1024ULL * 1024ULL));
    return true;
}

bool appendLog(const char* line) {
    File f = SD_MMC.open(LOG_PATH, FILE_APPEND);
    if (!f) return false;
    f.println(line);
    f.close();
    return true;
}

void textBounds(const char* s, uint8_t size, int16_t& w, int16_t& h) {
    int16_t x1, y1;
    uint16_t bw, bh;
    gfx->setTextSize(size);
    gfx->getTextBounds(s, 0, 0, &x1, &y1, &bw, &bh);
    w = bw;
    h = bh;
}

void drawText(const char* s, int x, int y, uint8_t size, uint16_t fg, uint16_t bg) {
    gfx->setTextSize(size);
    gfx->setTextColor(fg, bg);
    gfx->setCursor(x, y);
    gfx->print(s);
}

void drawCentered(const char* s, int cx, int cy, uint8_t size, uint16_t fg, uint16_t bg) {
    int16_t w, h;
    textBounds(s, size, w, h);
    drawText(s, cx - w / 2, cy - h / 2, size, fg, bg);
}

void drawRight(const char* s, int rx, int y, uint8_t size, uint16_t fg, uint16_t bg) {
    int16_t w, h;
    textBounds(s, size, w, h);
    drawText(s, rx - w, y, size, fg, bg);
}

void showCentered(const char* text, uint16_t fg, uint16_t bg) {
    gfx->fillScreen(bg);
    drawCentered(text, gfx->width() / 2, gfx->height() / 2, 3, fg, bg);
}

void colorTest() {
    struct { const char* name; uint16_t color; uint16_t text; } steps[] = {
        {"RED", RED, WHITE},     {"GREEN", GREEN, BLACK},
        {"BLUE", BLUE, WHITE},   {"WHITE", WHITE, BLACK},
        {"BLACK", BLACK, WHITE},
    };
    for (auto& s : steps) {
        showCentered(s.name, s.text, s.color);
        Serial.printf("[guide-tft] screen should be %s\n", s.name);
        delay(900);
    }
}

void orientationTest() {
    int w = gfx->width();
    int h = gfx->height();
    gfx->fillScreen(BLACK);
    gfx->drawRect(0, 0, w, h, WHITE);
    gfx->drawLine(0, 0, w - 1, h - 1, DGREY);
    drawText("TOP-LEFT", 4, 4, 2, YELLOW, BLACK);
    drawRight("TOP-RIGHT", w - 4, 4, 2, YELLOW, BLACK);
    drawText("BOTTOM-LEFT", 4, h - 20, 2, YELLOW, BLACK);
    drawRight("BOTTOM-RIGHT", w - 4, h - 20, 2, YELLOW, BLACK);
    char buf[32];
    snprintf(buf, sizeof(buf), "%d x %d  rot=%d", w, h, rotation);
    drawCentered(buf, w / 2, h / 2, 2, WHITE, BLACK);
    Serial.printf("[guide-tft] orientation: %d x %d, rotation=%d\n", w, h, rotation);
}

void fillSpeedTest() {
    const int passes = 10;
    uint32_t t0 = millis();
    for (int i = 0; i < passes; i++) {
        gfx->fillScreen((i & 1) ? BLUE : RED);
    }
    uint32_t dt = millis() - t0;
    Serial.printf("[guide-tft] full-screen fill: %.1f ms each (%d passes)\n", dt / (float)passes, passes);
    showCentered("fill test done", WHITE, BLACK);
}

// Roster mock-up laid out for landscape. flashOn toggles the SOS row highlight.
void drawRoster(bool flashOn) {
    int w = gfx->width();
    gfx->fillScreen(BLACK);

    gfx->fillRect(0, 0, w, 28, NAVY);
    drawText("GUIDE 0x01", 6, 4, 3, WHITE, NAVY);
    char buf[24];
    snprintf(buf, sizeof(buf), "%lus", (unsigned long)(millis() / 1000));
    drawRight(buf, w - 6, 8, 2, WHITE, NAVY);

    for (int i = 0; i < ROSTER_COUNT; i++) {
        const NodeRow& n = ROSTER[i];
        int y = 30 + i * 52;
        bool sos = strcmp(n.state, "SOS") == 0;
        bool out = strcmp(n.state, "OUT_PATH") == 0;

        uint16_t bg = BLACK;
        uint16_t fg = GREEN;
        if (out) fg = ORANGE;
        if (sos) {
            fg = WHITE;
            bg = flashOn ? RED : MAROON;
        }

        gfx->fillRect(0, y, w, 50, bg);
        gfx->drawFastHLine(0, y + 51, w, DGREY);

        snprintf(buf, sizeof(buf), "0x%02X", n.id);
        drawText(buf, 8, y + 4, 3, fg, bg);
        drawText(n.state, 8, y + 32, 2, fg, bg);

        snprintf(buf, sizeof(buf), "%us ago", n.lastSeenS);
        drawCentered(buf, w / 2 + 10, y + 16, 2, LGREY, bg);

        int barX = w - 88;
        uint16_t barColor = n.battery > 50 ? GREEN : (n.battery > 25 ? YELLOW : RED);
        gfx->drawRect(barX, y + 6, 80, 18, WHITE);
        gfx->fillRect(barX + 2, y + 8, (76 * n.battery) / 100, 14, barColor);
        snprintf(buf, sizeof(buf), "%u%%", n.battery);
        drawText(buf, barX + 4, y + 30, 2, WHITE, bg);
    }
}

// Both draw time and SD append time block the calling task. This measures how long each blocks.
void stressTest() {
    const int rounds = 30;
    uint32_t worstDraw = 0, worstSd = 0, sumDraw = 0, sumSd = 0;
    int sdFails = 0;

    Serial.printf("[guide-tft] stress: %d rounds, 1 roster redraw + 1 SD append per second (sd=%s)\n",
                  rounds, sdReady ? "on" : "OFF");

    for (int i = 0; i < rounds; i++) {
        uint32_t t0 = micros();
        drawRoster(i % 2 == 0);
        uint32_t drawUs = micros() - t0;
        sumDraw += drawUs;
        if (drawUs > worstDraw) worstDraw = drawUs;

        uint32_t sdUs = 0;
        if (sdReady) {
            char line[96];
            snprintf(line, sizeof(line), "%lu,STATUS,2,%lu,18.520400,73.856700,IN_PATH,87,-95,7",
                     (unsigned long)millis(), (unsigned long)logSeq++);
            t0 = micros();
            if (!appendLog(line)) sdFails++;
            sdUs = micros() - t0;
            sumSd += sdUs;
            if (sdUs > worstSd) worstSd = sdUs;
        }
        Serial.printf("[guide-tft]   #%02d draw=%.1f ms  sd=%.1f ms\n", i + 1, drawUs / 1000.0f, sdUs / 1000.0f);
        delay(1000);
    }

    Serial.printf("[guide-tft] stress result: draw avg %.1f / worst %.1f ms; sd avg %.1f / worst %.1f ms; sd failures %d\n",
                  sumDraw / 1000.0f / rounds, worstDraw / 1000.0f,
                  sumSd / 1000.0f / rounds, worstSd / 1000.0f, sdFails);
}

void dumpLog() {
    if (!sdReady) { Serial.println("[guide-tft] SD not ready"); return; }
    File f = SD_MMC.open(LOG_PATH, FILE_READ);
    if (!f) { Serial.println("[guide-tft] no log file yet"); return; }
    Serial.printf("[guide-tft] %s: %u bytes, first lines:\n", LOG_PATH, (unsigned)f.size());
    int lines = 0;
    while (f.available() && lines < 10) {
        Serial.printf("  %s\n", f.readStringUntil('\n').c_str());
        lines++;
    }
    f.close();
}

void printInfo() {
    Serial.printf("[guide-tft] chip %s rev %d, cpu %u MHz, flash %u B, psram %u B, heap %u B\n",
                  ESP.getChipModel(), ESP.getChipRevision(), (unsigned)getCpuFrequencyMhz(),
                  (unsigned)ESP.getFlashChipSize(), (unsigned)ESP.getPsramSize(), (unsigned)ESP.getFreeHeap());
}

void printMenu() {
    Serial.println("[guide-tft] c=color  o=orientation  f=fill speed  m=roster  s=stress 30s");
    Serial.println("[guide-tft] r=rotate  d=dump log  x=delete log  i=info");
}

void setup() {
    Serial.begin(115200);
    delay(500);
    Serial.println("\n[guide-tft] boot OK");
    printInfo();

    gfx->begin();
    gfx->invertDisplay(true);
    gfx->setRotation(rotation);
    showCentered("Guide Node TFT OK", WHITE, BLACK);
    Serial.println("[guide-tft] display init done -- you should see text on the screen");

    sdReady = initSd();
    printMenu();
}

void loop() {
    if (!Serial.available()) return;
    char c = Serial.read();
    switch (c) {
        case 'c': colorTest(); break;
        case 'o': orientationTest(); break;
        case 'f': fillSpeedTest(); break;
        case 'm': drawRoster(true); break;
        case 's': stressTest(); break;
        case 'r':
            rotation = (rotation + 1) % 4;
            gfx->setRotation(rotation);
            orientationTest();
            break;
        case 'd': dumpLog(); break;
        case 'x':
            if (sdReady) { SD_MMC.remove(LOG_PATH); logSeq = 0; Serial.println("[guide-tft] log deleted"); }
            break;
        case 'i': printInfo(); break;
        default: break;
    }
}
