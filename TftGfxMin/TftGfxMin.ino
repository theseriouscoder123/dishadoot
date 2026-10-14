#include <Arduino_GFX_Library.h>

// Bare-minimum ILI9341 test using the same Arduino_GFX setup as the earlier GandalfGate project.
// Wiring (the pins that worked in GandalfGate): CS 21, RST 14, DC 47, MOSI 45, SCLK 46,
// VCC 3V3, GND, LED -> 3V3. MISO is not used.

#define TFT_CS    21
#define TFT_DC    47
#define TFT_RST   14
#define TFT_MOSI  45
#define TFT_CLK   46

#define BLACK 0x0000
#define WHITE 0xFFFF
#define RED   0xF800
#define GREEN 0x07E0
#define BLUE  0x001F

Arduino_ESP32SPI* bus = new Arduino_ESP32SPI(TFT_DC, TFT_CS, TFT_CLK, TFT_MOSI, GFX_NOT_DEFINED);
Arduino_ILI9341* gfx = new Arduino_ILI9341(bus, TFT_RST);

void showColor(const char* name, uint16_t color, uint16_t textColor) {
    Serial.printf("[tft-gfx] %s\n", name);
    gfx->fillScreen(color);
    gfx->setTextColor(textColor);
    gfx->setTextSize(3);
    gfx->setCursor(40, 140);
    gfx->print(name);
    delay(1000);
}

void setup() {
    Serial.begin(115200);
    delay(500);
    Serial.println("\n[tft-gfx] boot OK");

    gfx->begin();
    gfx->invertDisplay(true);
    gfx->setRotation(2);
    Serial.println("[tft-gfx] init done. Screen should cycle RED, GREEN, BLUE, WHITE.");
}

void loop() {
    showColor("RED", RED, WHITE);
    showColor("GREEN", GREEN, BLACK);
    showColor("BLUE", BLUE, WHITE);
    showColor("WHITE", WHITE, BLACK);
}
