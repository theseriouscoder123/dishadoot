# CLAUDE.md — Project Context

Read this first. It captures every decision made so far so you don't re-litigate
settled choices or re-suggest rejected ones.

---

## What this is

The project is called **DishaDoot** (app, Guide display, Bluetooth name).

Solo 5th-semester ECE/CS capstone: an **offline LoRa mesh safety system for
hiking groups in India** (IN865 band). Two layers:

- **Layer 1** — GPS mesh nodes (Trail Nodes) + a Guide Node. Route-corridor
  deviation alerts, SOS flood with retry/ACK, multi-hop relay via TTL.
- **Layer 2** — a GPS-less "Child Beacon" located via RSSI multilateration from
  the Layer 1 nodes. **This is the patentable contribution**, not Layer 1.

Novelty framing is deliberately narrow: prior art (HEARD et al.) covers the mesh
+ SOS parts. The claim is specifically the GPS-less child beacon + route-corridor
disambiguation for the ambiguous two-hearer case. Don't overclaim the whole
system as novel in any report/patent text.

---

## Current status

Components are in hand: 3x **ESP32 DevKit-C (classic)** for Trail Nodes,
**Freenove ESP32-S3** (onboard SD) for the Guide Node, ILI9341 TFT, 4x NEO-6M,
and 4x E220-900M22S + antennas + pigtails. LoRa bring-up is **paused**: the E220 is
a bare 1.27mm castellated module and needs someone else to solder it (a possible
switch to the Ra-02/433MHz was discussed but not decided; do not act on it).

Phase 1 pure-logic modules are written and unit-tested (natively, no board):
frame encode/decode, de-dup cache, priority send queue, corridor check with
hysteresis, GPS fix-quality gate. Both node sketches boot and self-test these
over Serial.

Bring-up done without LoRa:
- Guide Node TFT + SD: `GuideTftTest/` passed (fill 32.9 ms, roster redraw 75.8 ms,
  SD append avg 6.8 / worst 16.7 ms).
- GPS on a Trail Node: `TrailGpsTest/` still unresolved (no valid NMEA yet).
- ESP-NOW standing in for LoRa: `GuideNode/` + `TrailNode/` run POLL/STATUS/ACK,
  SOS with retry/ACK and a physical button (GPIO 4: press = SOS, double press =
  stand down), corridor hysteresis, enrollment, and BLE to the phone at the same
  time. Positions come from `SimulatedWalker` by default (the demos are
  indoors). A real NEO-6M is opt-in: jumper **GPIO 13 to GND**, and even then
  the node keeps walking the simulator until a fix passes `FixQualityGate`, and
  falls back if the fix goes stale or the module stops talking. `pos` on the
  node's serial says which source is believed. Arrival ("reached the end") is
  not claimed while on real GPS -- the simulator is the only thing that knows
  it today.
- Phone app: `app/` (Flutter, Android). Setup is the first tab and the app is in
  charge until Start trek; trek dashboard, map with the corridor drawn to scale,
  GPX import, trail upload, per-trek SD logs with summaries, and an in-app
  simulator for working with no hardware. See `app/README.md` for the contract.
- Trail pipeline: GPX -> Douglas-Peucker -> packed whole-metre form with a
  CRC-32 id (`trail_codec.*`) -> BLE upload -> Guide carousel over the mesh.
  Nodes store it in NVS and report the id in STATUS.
- Walking speed is state, not a one-shot command: STATUS (20 bytes) reports it
  and the Guide resends SET_SPEED until it matches. POLL (6 bytes) carries the
  trek number; a new one sends a node back to the trailhead.
- Guide display has four screens: idle (no phone), setup mode (phone linked),
  trek (roster; amber PAUSED header while paused), and trek complete (after End
  trek, until the next setup change or 3 min). Logs are one file per trek under
  `/treks` on the SD card.
- Silence alarm: nothing heard from a node for 3 polls is an alert (roster node
  flag 0x80, `SILENT`/`HEARD` log rows), not a grey row.
- "Help is on the way" (CONFIG HELP_COMING, app command 0x10): the node shows a
  heartbeat on its LED and buzzer and confirms in STATUS pathState bit2.
- Trail nodes have a buzzer on GPIO 26 (KY-012): SOS chirp, help heartbeat,
  off-trail double beep. `buzz on` / `buzz off` over serial.
- The app reads the Guide's mesh counters (command 0x11, log tag 0xA5) and shows
  them on Setup, and reconnects by itself when BLE drops.
- Treks can be paused from the app (POLL flags bit1): nobody walks, the trek
  clock stops, setup stays locked.

Verify before handing over: `arduino-cli compile` both sketches (Guide:
`esp32:esp32:esp32s3:PartitionScheme=huge_app,PSRAM=opi`), `flutter test` +
`flutter analyze` in `app/`, and the native `tests_optional/` suites via g++.

---

## The radio is behind an interface now

Neither sketch calls `esp_now_send` any more. `libraries/MeshProtocol/src/radio.h`
defines `IRadio` plus the link framing (`wireEncode`/`wireDecode`, and the
`LINK_HDR` byte that carries *who transmitted this*, as opposed to the frame's
`srcId`, which is *who originated it*). Both sketches had their own copy of that
framing; now there is one, and it is tested.

- `radio_espnow.{h,cpp}` — the transport that has always been running, now as
  one implementation of something rather than the only thing there is.
  ESP32-guarded, so native builds skip it.
- `radio_lora.h` — `LoraRadioBase`: everything about a LoRa radio that is *not*
  the chip. Airtime, duty-cycle accounting, and refusing to transmit when the
  budget is spent. Two pure-virtual methods (`phyBegin`, `phySend`) plus
  `nowMs()` are all a driver has to supply, which is why the duty-cycle
  behaviour is unit-tested against a fake with no hardware at all.

**Adding the real radio is now: subclass `LoraRadioBase`, implement two methods,
change one line in each sketch.** Do not add send sites that bypass the
interface.

`RadioRx` carries `snrDb`, which ESP-NOW always reports as `SNR_NONE` rather
than a plausible-looking zero. Layer 2's RSSI multilateration will want real
numbers and a fabricated SNR would poison it.

## LoRa timing — the numbers the design has to live with

`libraries/MeshProtocol/src/lora_airtime.*` implements the Semtech time-on-air
formula, `airtime_budget.*` keeps a rolling duty-cycle account, and
`lora_params.h` holds the IN865 and 433 MHz channel plans. All of it is native,
unit-tested (`tests_optional/test_lora_airtime`, `test_airtime_budget`) and
independent of which module gets bought — **airtime is a property of the
modulation, not the carrier**.

`docs/lora-timing.md` is generated from that code by `tools/lora_timing`; do not
edit it by hand. What it shows, and what the protocol now has to answer for:

- **A poll round is seconds, not milliseconds.** POLL + 7 STATUS costs 0.51 s at
  SF7 but **3.17 s at SF10**, the spreading factor you would actually pick for
  range. **Handled:** mesh stats v2 (tag `0xA5`) now carries the airtime of a
  POLL and a STATUS as the Guide's own radio reports them, and the app clamps
  the poll slider to that floor plus 50% headroom, with a line saying why. On
  ESP-NOW it still works out at the old 2 s, so today's behaviour is unchanged;
  on LoRa it follows the spreading factor automatically. Nothing is hard-coded
  per radio -- ask `IRadio::airtimeUs`.
- **Relays double it.** A TTL flood re-sends the whole frame at every hop.
- **The roster must never go on the mesh.** 141 bytes is 1.35 s at SF10. It is
  BLE-only today and must stay that way.
- **SOS has to pre-empt the in-flight packet**, not just jump the queue: at SF10
  three queued STATUS frames put ten seconds in front of it.
- **The duty cycle, not airtime, is the binding constraint.** Checked against
  the Gazette on 2026-10-15. **G.S.R. 853(E) (10 Dec 2021)** governs 865-868 MHz
  and this project is a Table II device ("Tracking, Tracing and Data
  Acquisition" -- the note names avalanche-victim detection and person
  detection verbatim): **500 mW e.r.p., channel bandwidth up to 200 kHz,
  Adaptive Power Control required, duty cycle 10% for network access points and
  2.5% otherwise.** At 2.5% a trail node may send one STATUS every **2.7 s at
  SF7 and 16.5 s at SF10** -- roughly 3.5x tighter than the airtime floor the
  app currently clamps to. APC is a firmware obligation nothing has implemented.
- **The "433 MHz is only ~10 kHz wide" claim was wrong.** That cap came from
  GSR 698(E)/2015, which **G.S.R. 347(E) (9 May 2022) superseded; the new rules
  impose no occupied-bandwidth restriction**, so 125 kHz LoRa is not excluded
  there. The real objection to 433 is power: **10 mW e.r.p. against 500 mW at
  865 MHz is 17 dB**, which buys far more range than the lower carrier gives
  back. 865-868 is the better band, and it is the one the E220s already use.

## Settled decisions — do not re-open without being asked

**Toolchain: Arduino IDE with `.ino` sketches.**
We evaluated ESP-IDF and MicroPython and rejected both (no mature LLCC68 driver
for MicroPython; GC pauses hurt the timing-sensitive protocol; ESP-IDF adds
library-porting work for marginal gain). We also built a full PlatformIO version
first, then switched to Arduino IDE by preference. Note: the Arduino core runs on
top of ESP-IDF/FreeRTOS, so `xTaskCreatePinnedToCore()`,
`esp_sleep_enable_timer_wakeup()` etc. are all still available and should be used
where the protocol needs precise control.

**Radio: EBYTE E220-900M22S (LLCC68 chip), SPI, driven via RadioLib.**
Explicitly NOT the E220-900T22D (UART/transparent variant with onboard SMA) —
that module's onboard MCU abstracts away the register-level SF/BW/CR control the
airtime plan needs, adds latency between packet arrival and application code, and
gives coarser RSSI readback that Layer 2's localization depends on.

**Antenna: SMA-female-to-IPEX pigtail (non-bulkhead, ~₹45) + 868MHz SMA whip
(~₹61), ~₹106/node.** This is a bench prototype, not a field-deployable build, so
the cheaper flying pigtail beats the panel-mount bulkhead version. Every node
needs one — the GPS module's built-in antenna is a separate RF path (1.575GHz
satellite RX) and does not serve the LoRa radio at all.

**Display: SPI TFT with an ILI9341 driver, 240x320, via Arduino_GFX** ("GFX
Library for Arduino" by moononournation, `Arduino_ESP32SPI` bus +
`Arduino_ILI9341`). Chosen over e-ink on cost (already owned). The panel **needs
`gfx->invertDisplay(true)`**. Replaced TFT_eSPI (previously settled) because
Arduino_GFX is already proven on this exact panel and the Freenove S3, needs no
edits to library files, and works on ESP32 core 3.3.1. Consequence: the backlight
draws continuous current, so the original power budget table (built around
e-ink's near-zero idle) is stale and must be re-measured with the real panel.

**GPS: NEO-6M with EPROM on both node types.** Consistency across node types
matters more than picking the "better" chip here.

**Firmware structure:** shared logic lives in an Arduino library
(`libraries/MeshProtocol/`) that both sketches include, rather than duplicated
into each sketch folder. Keep it that way — two copies will drift.

---

## Known gotchas

- **TinyGPS++**: the Arduino Library Manager / PlatformIO registry entry has
  served a stale, buggy 0.92 build. If GPS parsing behaves oddly, install from
  the GitHub ZIP instead.
- **ESP32 core 3.3.1**: `File` is not in the global namespace here. Add
  `using fs::File;` after the includes in any sketch using SD/SD_MMC.
- **Freenove S3 GPIO 8-13, 15-18 are the camera pins.** Free to use with no camera
  attached, but the first display attempt on 10/9/8/11/12 gave a white screen; the
  pins below are the ones proven on this panel. The Guide runs with OPI PSRAM
  enabled, which takes GPIO 35-37: never assign those.
- **NEO-6M module LED** (GY-GPS6MV2) is the fix/time-pulse indicator, not a power
  LED: dark while searching, blinks once there is a fix.
- **Freenove ESP32-S3 SD**: confirmed working on SDMMC 1-bit (CLK 39, CMD 38,
  D0 40, `SD_MMC.h`), which keeps SD off the SPI bus.
- **Wire formats are written twice.** The trail encoding exists in C++
  (`trail_codec.cpp`) and Dart (`packed_trail.dart`); both test suites pin the
  same three compiled-trail ids (89CF4BDA, 36017CF4, 7008D652). The BLE packets
  exist in `GuideNode.ino` and `protocol.dart`. Change one side, change the other.
- **Flutter const screens never rebuild.** A `const` widget whose parent rebuilds
  is reused as-is, so a screen that reads `GuideLink.instance` must listen to it
  itself (`ListenableBuilder`). This froze the SOS banner and the Log tab once.
- **Guide phone commands run on the loop task.** BLE `onWrite` only enqueues;
  `drainPhoneCommands()` applies them. Never touch mesh state from a NimBLE callback.
  The same goes for SD files: `onDisconnect` only clears a flag and the loop closes
  any open log stream.
- **Arduino prototype hoisting.** The IDE inserts auto-generated prototypes above
  the first function body. Any struct used in a function signature (RowSnapshot,
  GroupCounts, LogListEntry) must be defined in the globals block above it, and
  display modes are plain `uint8_t` constants rather than an enum for the same reason.
- **Guide display runs on the loop task, not a separate RTOS task.** Wi-Fi and
  NimBLE already run on core 0; a display task on core 1 would share the core
  with the loop anyway and need a lock around the roster. Instead every screen
  redraws only regions that changed and animation frames are a few ms.
- **ESP32 classic pin constraints**: avoid GPIO 0/2/15 (boot strapping), GPIO
  6-11 (internal flash, unusable). GPIO 34+ are input-only.

---

## Draft pin map (Trail Node, ESP32 DevKit-C classic)

Confirm on wiring; nothing here is validated against hardware yet.

- SPI (VSPI): SCK 18, MISO 19, MOSI 23, CS 5
- LoRa BUSY: GPIO 4, DIO1/IRQ: GPIO 27, RESET: GPIO 25
- GPS UART2: RX 16, TX 17
- SOS button: GPIO 34 in this draft, but the code uses **GPIO 4** with
  `INPUT_PULLUP` -- 34 is input-only with no internal pull-up
- GPS enable jumper: GPIO 13 to GND (active low, internal pull-up)
- Buzzer (PWM): GPIO 26, Status LED: GPIO 32
- Battery voltage sense (ADC): GPIO 33

## Guide Node pin map (Freenove ESP32-S3) — confirmed on hardware

- TFT (Arduino_GFX, ILI9341): CS 21, DC 47, RST 14, MOSI 45, SCLK 46, MISO unused,
  VCC 3V3, backlight LED pin to 3V3
- microSD (SDMMC 1-bit): CLK 39, CMD 38, D0 40
- LoRa SPI pins for the Guide Node are still to be chosen (E220 paused).

---

## Agreed software improvements — build these in, they are not optional extras

**Layer 1:**
1. **Time-synced wake** — `POLL` carries a "next poll in N seconds" field so
   Trail Nodes deep-sleep most of the interval instead of holding RX open.
   Biggest power win available.
2. **Corridor hysteresis** — flag `OUT_PATH` at 100m, only clear back to
   `IN_PATH` at 80m. Prevents GPS-jitter flicker at the boundary. (Implemented.)
3. **GPS fix-quality gating** — reject fixes below a min satellite count or above
   a max HDOP before trusting them for corridor checks or STATUS broadcasts.
   (Implemented.)
4. **Store-and-forward for STATUS** — bounded hold-and-retry-once on the next
   cycle instead of silently dropping a missed relay.
5. **Three-state SOS feedback** — distinct buzzer/LED patterns for
   *sending → relayed-unconfirmed → ACK'd-by-Guide*, so the person pressing the
   button knows it got through.
6. **Passive RSSI/SNR logging on every received packet** (not just during formal
   range tests) — builds a free Layer 2 calibration dataset from routine testing.

**Layer 2:**
7. **SNR-weighted WCL**, not distance-only `1/d²` weighting.
8. **Outlier rejection** before averaging — one multipath reading shouldn't drag
   the estimate.
9. **Kalman filter prioritized over moving-average** smoothing (was a stretch
   goal; promoted). Also yields a velocity estimate, which is independently
   useful ("beacon moving away from corridor" is itself alert-worthy).
10. **Real confidence estimate** from hearer count + geometric spread (GDOP) +
    residual fit error — not a vague "rough indicator".
11. **BLE opportunistic sync** (Guide Node → phone) — pushes the SD log when back
    in range. Software-only, no new hardware. Partially closes the
    outside-world-escalation gap prior art leaves unbuilt; frame it honestly as
    opportunistic, not real-time.

---

## Future scope — accepted but deliberately NOT in Phases 1-3

- **IMU (MPU6050, ~₹80-150)** — fall/immobility detection fused with off-route
  state to auto-escalate SOS. Cheap, I2C, and arguably higher real safety value
  than the RSSI work. Prioritize over other stretch goals if time allows.
- **Solar trickle panel on the Guide Node (~₹200-400)** — only if Phase 3's real
  measured battery life falls short. Don't add speculatively.

Considered, not committed: barometric altimeter (BMP280) for elevation-aware
corridor checks on switchbacks. Explicitly out of scope: satellite SOS uplink
(cost/complexity) — stays documented as future work only.

---

## Phase plan

**Phase 1 — Radio foundation + frame format.** Bare LoRa link between 2 nodes on
IN865 (865.0625 / 865.4025 / 865.9850 MHz), measure Time-on-Air at SF7/SF8, frame
format, de-dup, priority queue, passive RSSI/SNR logging from day one.

**Phase 2 — GPS, corridor logic, full mesh protocol.** GPS + fix gating, corridor
check with hysteresis, POLL/STATUS/ACK cycle with time-synced wake, 2nd-3rd Trail
Node with TTL relay, SOS flood + retry/ACK, store-and-forward, three-state SOS
feedback.

**Phase 3 — Guide Node integration + Layer 1 validation.** Display, SD logging,
SPI pin plan execution, full integration test, range/battery characterization
(including re-measuring power budget with the real TFT), unit tests for NMEA
parsing and corridor math.

**Phase 4+ — Layer 2.** Not yet detailed. Beacon firmware, calibration walk +
path-loss fitting, WCL with the improvements above, trilateration stretch goal,
Python simulator for offline tuning before field trials, honest error-bar
reporting, BLE sync.

---

## Working preferences

- Point out real problems directly rather than agreeing by default — catching the
  missing LoRa antenna and the wrong-module-swap reasoning earlier was more
  valuable than validation would have been.
- Verify code actually compiles/passes before claiming it works; say plainly what
  couldn't be verified and why.
- Prices in ₹, India sourcing (Robu.in, Hubtronics.in are the usual suppliers).
