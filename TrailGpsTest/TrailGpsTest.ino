#include <Arduino.h>
#include <TinyGPSPlus.h>
#include "gps_gate.h"

using namespace mesh;

// Step 1 bring-up: NEO-6M on a classic ESP32 DevKit (Trail Node).
// Wiring: GPS TX -> GPIO16 (ESP32 RX2), GPS RX -> GPIO17 (ESP32 TX2),
//         GPS VCC -> 3V3, GPS GND -> GND.
// Needs open sky (window at minimum). Indoors a fix may never arrive.
//
// Serial monitor @115200. Commands: 'r' toggle raw NMEA, 'p' toggle parsed line.

constexpr int GPS_RX_PIN = 16;
constexpr int GPS_TX_PIN = 17;
constexpr uint32_t GPS_BAUD = 9600;
constexpr uint32_t BAUD_CANDIDATES[] = {9600, 38400, 115200, 4800, 19200, 57600};
uint32_t activeBaud = GPS_BAUD;

HardwareSerial gpsSerial(2);
TinyGPSPlus gps;
TinyGPSCustom satsInView(gps, "GPGSV", 3); // total satellites the module can hear, fix or not
FixQualityGate gate;

bool rawMode = false;
bool parsedMode = true;
uint32_t bootMs = 0;
uint32_t ttffMs = 0;
bool ttffReported = false;
bool noDataWarned = false;

// Listens 2s at each candidate baud and counts "$G" pairs (start of $GPxxx/$GNxxx).
// Wrong baud gives binary garbage with ~0 of them; the right one gives several per second.
void scanBaud() {
    Serial.println("\n[gps-test] scanning baud rates (2s each)...");
    uint32_t bestBaud = 0;
    uint32_t bestHits = 0;

    for (uint32_t rate : BAUD_CANDIDATES) {
        gpsSerial.end();
        gpsSerial.begin(rate, SERIAL_8N1, GPS_RX_PIN, GPS_TX_PIN);

        uint32_t total = 0, printable = 0, hits = 0;
        uint8_t prev = 0;
        uint32_t start = millis();
        while (millis() - start < 2000) {
            while (gpsSerial.available()) {
                uint8_t b = gpsSerial.read();
                total++;
                if ((b >= 0x20 && b <= 0x7E) || b == '\r' || b == '\n') printable++;
                if (prev == '$' && b == 'G') hits++;
                prev = b;
            }
        }
        Serial.printf("[gps-test]   %6lu baud: %4lu bytes, %4lu printable, %2lu NMEA starts\n",
                      (unsigned long)rate, (unsigned long)total,
                      (unsigned long)printable, (unsigned long)hits);
        if (hits > bestHits) {
            bestHits = hits;
            bestBaud = rate;
        }
    }

    if (bestBaud != 0) {
        activeBaud = bestBaud;
        Serial.printf("[gps-test] using %lu baud\n\n", (unsigned long)activeBaud);
    } else {
        Serial.println("[gps-test] no baud rate produced NMEA. Check the GPS TX -> GPIO16 wire and power.\n");
    }
    gpsSerial.end();
    gpsSerial.begin(activeBaud, SERIAL_8N1, GPS_RX_PIN, GPS_TX_PIN);
}

// A powered GPS drives its TX line high while idle, which beats the ESP32's weak pull-down.
// A floating wire or an unpowered module lets the pull-down win, so the pin reads low.
void probeRxLine() {
    gpsSerial.end();
    pinMode(GPS_RX_PIN, INPUT_PULLDOWN);
    delay(50);

    const uint32_t samples = 20000;
    uint32_t highs = 0, transitions = 0;
    int last = digitalRead(GPS_RX_PIN);
    for (uint32_t i = 0; i < samples; i++) {
        int v = digitalRead(GPS_RX_PIN);
        highs += v;
        if (v != last) transitions++;
        last = v;
        delayMicroseconds(20);
    }
    uint32_t pct = highs * 100 / samples;

    Serial.printf("[gps-test] line probe GPIO%d: %lu%% high, %lu transitions\n",
                  GPS_RX_PIN, (unsigned long)pct, (unsigned long)transitions);
    if (pct >= 85) {
        Serial.println("[gps-test]   -> something is driving this pin HIGH: GPS TX is connected and powered.");
    } else if (pct <= 10 && transitions < 50) {
        Serial.println("[gps-test]   -> nothing drives this pin: wire not reaching GPS TX, or GPS unpowered.");
    } else {
        Serial.println("[gps-test]   -> mixed/noisy: partly connected or picking up interference.");
    }
    gpsSerial.begin(activeBaud, SERIAL_8N1, GPS_RX_PIN, GPS_TX_PIN);
}

void printParsedLine() {
    uint32_t sats = gps.satellites.isValid() ? gps.satellites.value() : 0;
    double hdop = gps.hdop.isValid() ? gps.hdop.hdop() : 99.9;
    bool fix = gps.location.isValid();

    GpsFixQuality q{static_cast<uint8_t>(sats > 255 ? 255 : sats), hdop};
    bool trusted = fix && gate.isTrustworthy(q);

    Serial.printf("[gps] t=%lus fix=%s gate=%s sats=%lu hdop=%.1f",
                  (unsigned long)((millis() - bootMs) / 1000),
                  fix ? "YES" : "no ",
                  trusted ? "TRUSTED " : "rejected",
                  (unsigned long)sats, hdop);

    if (fix) {
        Serial.printf(" lat=%.6f lon=%.6f age=%lums",
                      gps.location.lat(), gps.location.lng(),
                      (unsigned long)gps.location.age());
    }
    Serial.printf(" inView=%s", satsInView.isValid() ? satsInView.value() : "?");
    Serial.printf(" | validSentences=%lu chars=%lu fixSentences=%lu badChecksum=%lu\n",
                  (unsigned long)gps.passedChecksum(),
                  (unsigned long)gps.charsProcessed(),
                  (unsigned long)gps.sentencesWithFix(),
                  (unsigned long)gps.failedChecksum());
}

void setup() {
    Serial.begin(115200);
    delay(500);
    gpsSerial.begin(GPS_BAUD, SERIAL_8N1, GPS_RX_PIN, GPS_TX_PIN);
    bootMs = millis();

    Serial.println("\n[gps-test] boot OK");
    Serial.printf("[gps-test] UART2 rx=%d tx=%d @ %lu baud\n", GPS_RX_PIN, GPS_TX_PIN, (unsigned long)GPS_BAUD);
    Serial.println("[gps-test] commands: r = raw NMEA on/off, p = parsed line on/off");
    Serial.println("[gps-test] TTFF is measured from boot. Reset via EN button keeps GPS powered = hot start.");
    Serial.println("[gps-test] 'b' = rescan baud rate, 'l' = probe the RX line level\n");
    scanBaud();
    bootMs = millis();
}

void loop() {
    while (gpsSerial.available()) {
        char c = gpsSerial.read();
        if (rawMode) Serial.write(c);
        gps.encode(c);
    }

    while (Serial.available()) {
        char c = Serial.read();
        if (c == 'r') {
            rawMode = !rawMode;
            Serial.printf("\n[gps-test] raw NMEA %s\n", rawMode ? "ON" : "OFF");
        } else if (c == 'p') {
            parsedMode = !parsedMode;
            Serial.printf("\n[gps-test] parsed line %s\n", parsedMode ? "ON" : "OFF");
        } else if (c == 'b') {
            scanBaud();
        } else if (c == 'l') {
            probeRxLine();
        }
    }

    if (!ttffReported && gps.location.isValid()) {
        ttffMs = millis() - bootMs;
        ttffReported = true;
        Serial.printf("\n[gps-test] *** FIRST FIX after %.1f s ***\n\n", ttffMs / 1000.0f);
    }

    if (!noDataWarned && millis() - bootMs > 5000 && gps.charsProcessed() < 10) {
        noDataWarned = true;
        Serial.println("\n[gps-test] WARNING: <10 chars from GPS after 5s. Check wiring:");
        Serial.println("[gps-test]   GPS TX -> GPIO16, GPS RX -> GPIO17, 3V3, GND. Try swapping TX/RX.\n");
    }

    static uint32_t lastPrint = 0;
    if (parsedMode && !rawMode && millis() - lastPrint >= 1000) {
        lastPrint = millis();
        printParsedLine();
    }
}
