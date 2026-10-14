# DishaDoot -- Offline Group-Safety Mesh (Arduino IDE Setup)

## Structure

```
libraries/MeshProtocol/   Shared logic: frame format, de-dup cache, priority
                          queue, corridor hysteresis check, GPS fix-quality
                          gate. One copy, used by both sketches below.
TrailNode/TrailNode.ino   Trail Node sketch (ESP32 DevKit-C classic)
GuideNode/GuideNode.ino   Guide Node sketch (Freenove ESP32-S3)
app/                      DishaDoot -- the leader's Flutter app, over BLE to the
                          Guide. See app/README.md for the wire contract.
tests_optional/           Native unit tests for the logic in MeshProtocol/src.
                          Arduino IDE has no built-in test runner, so these
                          are optional extras -- see the note at the bottom.
```

## 1. Install the shared library

Arduino IDE only looks for libraries in one place: your sketchbook's
`libraries/` folder.

- **Windows:** `Documents\Arduino\libraries\`
- **Mac:** `~/Documents/Arduino/libraries/`
- **Linux:** `~/Arduino/libraries/`

Copy the whole `MeshProtocol` folder (not just its contents) from this zip
into that `libraries/` folder, so you end up with:
`.../Arduino/libraries/MeshProtocol/library.properties`, etc.

Restart Arduino IDE after copying it in, so it picks up the new library.

## 2. Install board support + other libraries

Via **Boards Manager** (Tools -> Board -> Boards Manager): install "esp32
by Espressif Systems" if you haven't already.

Via **Library Manager** (Tools -> Manage Libraries): install
- **RadioLib** (by jgromes)
- **TinyGPSPlus** (by Mikal Hart) -- if this behaves oddly later (wrong
  version), uninstall it and instead download the ZIP from
  `github.com/mikalhart/TinyGPSPlus` and use Sketch -> Include Library ->
  Add .ZIP Library, same reasoning as the PlatformIO pin we did earlier.
- **GFX Library for Arduino** (by moononournation) -- only needed for the Guide
  Node display, see step 3.

## 3. Display config (Arduino_GFX)

The Guide Node's ILI9341 TFT uses Arduino_GFX, which takes its pins in the
sketch itself. There is no library file to edit. The pins that work on the
Freenove ESP32-S3:

| TFT pin | ESP32-S3 GPIO |
|---|---|
| CS | 21 |
| DC | 47 |
| RST | 14 |
| MOSI (SDI) | 45 |
| SCLK (SCK) | 46 |
| VCC, LED (backlight) | 3V3 |
| GND | GND |

MISO is not used. The panel needs `gfx->invertDisplay(true)`. See
`GuideTftTest/GuideTftTest.ino` for the working setup. Sketches that use SD
need `using fs::File;` after the includes on ESP32 core 3.3.1.

## Bring-up sketches (no LoRa needed)

```
TrailGpsTest/    NEO-6M on a Trail Node: baud scan, line probe, fix quality
GuideTftTest/    Guide Node TFT + SD: colours, roster mock-up, SD stress test
TftGfxMin/       Minimal display test (colour cycle only)
TftSpiMin/       Same test with raw SPI and no display library
EspNowMesh/      Mesh protocol over ESP-NOW as a fake radio (all boards)
```

## 4. Flashing

Each sketch is opened and flashed independently -- this is the one place
where the ".ino = one at a time" instinct you started with is correct:

1. File -> Open -> select `TrailNode/TrailNode.ino`
2. Tools -> Board -> select "ESP32 Dev Module"
3. Plug in the Trail Node, select the right port under Tools -> Port
4. Click Upload
5. Once done, close this window (or open a second IDE window), File -> Open
   -> `GuideNode/GuideNode.ino`
6. Tools -> Board -> select the Freenove/ESP32-S3 board entry (e.g. "ESP32S3
   Dev Module" -- check Freenove's own board guide for the exact one they
   recommend, since ESP32-S3 has several sub-variants depending on flash/PSRAM)
7. Plug in the Guide Node, select its port, Upload

## Optional: keep the native tests around

The four unit test suites in `tests_optional/` don't run inside Arduino IDE
-- there's no native test target here. Two ways to still use them without
switching your whole workflow back:

- Keep a lightweight PlatformIO install around *just* for `pio test -e
  native` (a `platformio.ini` with only the native env, pointing `lib_dir`
  at `libraries/MeshProtocol/src`) -- flash from Arduino IDE, test from
  PlatformIO's CLI. Ask if you want this generated.
- Or manually compile with g++ if you have MinGW/a C++ compiler on PATH,
  same way I verified the logic during development.

Either is optional -- the sketches themselves don't depend on this.
