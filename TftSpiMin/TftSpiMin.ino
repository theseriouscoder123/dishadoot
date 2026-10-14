#include <Arduino.h>
#include <SPI.h>

// Bare-minimum ILI9341 test: raw SPI, no TFT_eSPI, no User_Setup.h.
// Reads the controller ID, then cycles the whole screen red / green / blue.
// Wiring: MOSI 11, MISO 13 (optional), SCLK 12, CS 10, DC 9, RST 8, VCC 3V3, GND, LED -> 3V3.

constexpr int PIN_MOSI = 11;
constexpr int PIN_MISO = 13;
constexpr int PIN_SCLK = 12;
constexpr int PIN_CS = 10;
constexpr int PIN_DC = 9;
constexpr int PIN_RST = 8;

constexpr uint8_t MADCTL_VALUE = 0x48; // if red and blue look swapped, try 0x40

SPIClass tftSpi(FSPI);
const SPISettings writeSettings(10000000, MSBFIRST, SPI_MODE0);
const SPISettings readSettings(2000000, MSBFIRST, SPI_MODE0);

void writeCmd(uint8_t cmd, const uint8_t* data = nullptr, size_t len = 0) {
    tftSpi.beginTransaction(writeSettings);
    digitalWrite(PIN_CS, LOW);
    digitalWrite(PIN_DC, LOW);
    tftSpi.transfer(cmd);
    if (len) {
        digitalWrite(PIN_DC, HIGH);
        tftSpi.writeBytes(data, len);
    }
    digitalWrite(PIN_CS, HIGH);
    tftSpi.endTransaction();
}

void readId() {
    uint8_t raw[4] = {0};
    tftSpi.beginTransaction(readSettings);
    digitalWrite(PIN_CS, LOW);
    digitalWrite(PIN_DC, LOW);
    tftSpi.transfer(0xD3); // Read ID4: dummy byte, then 00 93 41 on an ILI9341
    digitalWrite(PIN_DC, HIGH);
    for (int i = 0; i < 4; i++) raw[i] = tftSpi.transfer(0x00);
    digitalWrite(PIN_CS, HIGH);
    tftSpi.endTransaction();

    Serial.printf("[tft-min] ID4 bytes: %02X %02X %02X %02X (expect xx 00 93 41)\n",
                  raw[0], raw[1], raw[2], raw[3]);
    if (raw[2] == 0x93 && raw[3] == 0x41) {
        Serial.println("[tft-min] ILI9341 answered: SPI, CS, DC and MISO all work.");
    } else if ((raw[1] == 0xFF && raw[2] == 0xFF) || (raw[1] == 0x00 && raw[2] == 0x00)) {
        Serial.println("[tft-min] no answer: MISO probably not wired (fine), or CS/SCK wrong. Judge by the screen.");
    } else {
        Serial.println("[tft-min] unexpected ID: possibly a different controller. Judge by the screen.");
    }
}

void fillScreen(uint16_t color) {
    const uint8_t colAddr[] = {0x00, 0x00, 0x00, 0xEF}; // 0..239
    const uint8_t rowAddr[] = {0x00, 0x00, 0x01, 0x3F}; // 0..319
    writeCmd(0x2A, colAddr, 4);
    writeCmd(0x2B, rowAddr, 4);

    uint8_t line[480];
    for (int i = 0; i < 240; i++) {
        line[i * 2] = color >> 8;
        line[i * 2 + 1] = color & 0xFF;
    }

    tftSpi.beginTransaction(writeSettings);
    digitalWrite(PIN_CS, LOW);
    digitalWrite(PIN_DC, LOW);
    tftSpi.transfer(0x2C);
    digitalWrite(PIN_DC, HIGH);
    for (int y = 0; y < 320; y++) tftSpi.writeBytes(line, sizeof(line));
    digitalWrite(PIN_CS, HIGH);
    tftSpi.endTransaction();
}

void setup() {
    Serial.begin(115200);
    delay(500);
    Serial.println("\n[tft-min] boot OK");

    pinMode(PIN_CS, OUTPUT);
    pinMode(PIN_DC, OUTPUT);
    pinMode(PIN_RST, OUTPUT);
    digitalWrite(PIN_CS, HIGH);

    tftSpi.begin(PIN_SCLK, PIN_MISO, PIN_MOSI, -1);

    digitalWrite(PIN_RST, HIGH);
    delay(10);
    digitalWrite(PIN_RST, LOW);
    delay(20);
    digitalWrite(PIN_RST, HIGH);
    delay(150);

    writeCmd(0x01); // software reset
    delay(150);
    readId();

    writeCmd(0x11); // sleep out
    delay(120);
    const uint8_t pixFmt = 0x55; // 16 bit per pixel
    writeCmd(0x3A, &pixFmt, 1);
    const uint8_t madctl = MADCTL_VALUE;
    writeCmd(0x36, &madctl, 1);
    writeCmd(0x21); // display inversion on, this panel needs it
    writeCmd(0x29); // display on
    delay(20);

    Serial.println("[tft-min] init sent. Screen should cycle red, green, blue every second.");
}

void loop() {
    Serial.println("[tft-min] RED");
    fillScreen(0xF800);
    delay(1000);
    Serial.println("[tft-min] GREEN");
    fillScreen(0x07E0);
    delay(1000);
    Serial.println("[tft-min] BLUE");
    fillScreen(0x001F);
    delay(1000);
}
