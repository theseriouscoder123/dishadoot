# DishaDoot — Offline Group-Safety Mesh for Hikers — Full Project Plan (Layer 1 + Layer 2)
### Complete handoff document — carry this single file into your next chat

**Project type:** 5th-semester solo engineering project, ~10–12 weeks
**Hardware constraint:** ESP32 DevKit, ESP32-S3, Pi Pico 2W, Raspberry Pi Zero 2W, Raspberry Pi 4B only
**Patent target:** India, provisional filing, IN865 band (865–867 MHz)
**Core rule:** Don't replicate any single existing project (e.g. "HEARD") point-by-point — prior art is literature-review context only. Novelty is built entirely in **software/firmware**, not new hardware.

---

## 1. Two-layer strategy

- **Layer 1** — a solid, deliberately unremarkable baseline satisfying the core concept (offline mesh, GPS, multi-hop relay, SOS, route awareness). Optimized for reliability, not cleverness.
- **Layer 2** — your actual novel contribution: a GPS-less **Child Beacon**, located via RSSI-based multilateration from Layer 1's existing GPS-equipped nodes. Built entirely on top of Layer 1 in firmware — no new radio hardware type, no new hardware tier beyond the one additional device class.

---

## 2. Prior art landscape (for your literature review — not a blueprint)

- **HEARD** (Bologna Bachelor's thesis, github.com/luciobaiocchi/heard) — ESP32+GPS+LoRa, route-corridor deviation check, e-ink "Core," 3-message poll protocol. Explicitly left unbuilt: fall/immobility detection, any fixed relay tier, basestation/outside-world escalation — and its "child device" concept was never actually built. **This last gap is exactly what your Layer 2 completes.**
- **Meshtastic** / **MeshCore** — dominant open-source LoRa mesh firmware ecosystems, no route-deviation or child-beacon concept.
- **GoTenna Mesh / Beartooth** — commercial, closed-source, no route logic.
- Academic paper: *"LoRa Mesh-Based IoT GPS Tracking System for Mountain Climbers"* (IIETA, 2024) — similar GPS+LoRa tracker, lists SOS/environmental sensing as future work.

**Takeaway:** the base concept is heavily prior-arted; RSSI-based localization itself is decades-old wireless-sensor-network research. Your defensible novelty is the *specific combination*: a GPS-less low-power child-safety beacon, in a LoRa hiking-mesh context, with position ambiguity resolved via the group's own pre-loaded route corridor.

---

## 3. System architecture — full system

```mermaid
flowchart TB
    G["Guide Node ×1 (ESP32-S3)<br/>GPS · LoRa · display · SD log<br/>RSSI aggregation + localization<br/>Node ID 0x01"]
    T1["Trail Node 1 (ESP32)<br/>GPS · LoRa · button/buzzer"]
    T2["Trail Node 2 (ESP32)"]
    T3["Trail Node 3 (ESP32)"]
    C["Child Beacon (Pi Pico 2W)<br/>LoRa ping only — NO GPS"]
    G <-->|LoRa broadcast/relay| T1
    G <-->|LoRa broadcast/relay| T2
    T1 <-->|relay when out of Guide's direct range| T3
    T2 <-->|relay| T3
    C -.->|BEACON ping, heard by ≥2 GPS nodes| T1
    C -.->|BEACON ping| T2
    C -.->|BEACON ping| G
```

Layer 1 nodes form a flat peer mesh. The Child Beacon doesn't participate in the mesh protocol at all — it only transmits; any Layer 1 node that hears it reports the reception back toward the Guide Node, which does the position math. Pi Zero 2W (relay) and Pi 4B (basecamp) remain architected-but-not-built stretch goals, out of scope for this document.

---

## 4. Regulatory baseline (India) — confirmed, don't deviate

- **865–867 MHz (IN865)** is the only de-licensed LoRa band in India — confirmed against the WPC/DoT delicensing notification (GSR 564(E)) and the 2021 SRD exemption rules.
- **Full 868 MHz (863–870 MHz, EU allocation) is NOT license-free in India** — only the narrower 865–867 MHz slice is. Modules marketed "868/915 MHz" must be explicitly firmware-configured off factory default.
- **915 MHz (US/Australia ISM)** is not part of India's de-licensed spectrum — don't use it.
- Default channel plan: **865.0625 / 865.4025 / 865.9850 MHz.**
- No individual WPC license needed for personal/educational use at ≤1 W EIRP.

---

# PART A — LAYER 1

## 5. Bill of materials — Layer 1

### 5.1 Trail Node ×2–3 (ESP32 DevKit)

| Component | Spec | Approx ₹ | Notes |
|---|---|---|---|
| MCU | ESP32 DevKit-C (classic, dual Xtensa LX6) | 350–500 | |
| LoRa | **EBYTE E220-900M22S** — LLCC68, 850–930 MHz tunable, 22 dBm, SPI, IPEX | 299 | Confirmed in stock, Robu.in SKU 06207. **Identical part on every node.** Configure to IN865 channels in firmware — never leave at 868/915 factory default |
| Antenna | External tuned SMA whip via IPEX pigtail | 150–300 | Chosen over internal/FPC for a clean, predictable RF baseline while range-testing |
| GPS | u-blox NEO-6M w/ EPROM + external active antenna | 267 | Confirmed in stock (Robu.in). GPS+SBAS/GAGAN only. *Open decision — see Section 5.3 alternative* |
| Battery | 1× 18650 Li-ion, 2500–3500 mAh | 150–250 | |
| Charge/protect | TP4056 with protection | 40–80 | |
| **Battery voltage sensing** | Resistor divider into an ADC pin | ~20 | **Add — needed to actually populate the `battery%` field your own protocol requires** |
| **Power switch** | Hard on/off | ~20–40 | **Add — don't rely solely on firmware sleep for a multi-day worn device** |
| Feedback | Piezo buzzer + status LED + tactile SOS button | 60–100 | No display needed on this tier |
| Enclosure | Weatherproof project box, IP54+ | 150–300 | |
| **Subtotal/unit** | | **~1,540–2,110** | ×2–3 units |

### 5.2 Guide Node ×1 (ESP32-S3)

| Component | Spec | Approx ₹ | Notes |
|---|---|---|---|
| MCU | ESP32-S3 DevKit (dual LX7, PSRAM) | 550–750 | |
| LoRa | Same E220-900M22S (LLCC68) | 299 | Keep identical across the whole system |
| Antenna | Same tuned SMA whip | 150–300 | |
| GPS | ATGM336H or NEO-6M (match Trail Node choice) | 250–350 | Consistency matters more than which one here |
| Display | **2.9" e-ink module (recommended)** | 1200–1800 | Low idle power, sunlight-readable. *Open decision: an SPI TFT alternative was considered — fine if intentional, but a TFT backlight draws continuous mA vs. e-ink's near-zero idle. Pick one and update Section 9's power budget accordingly.* |
| Storage | microSD + level-shifted holder | 100–150 | |
| Battery | 2× 18650 in parallel | 300–500 | Works hardest — give it headroom |
| Battery voltage sensing | Resistor divider | ~20 | Add |
| Power switch | Hard on/off | ~20–40 | Add |
| Button | Tactile SOS | 30–50 | |
| Enclosure | Weatherproof box with display cutout | 200–350 | |
| **Subtotal** | | **~3,120–4,610** | |

**Layer 1 total: ~₹5,660–7,830** (2–3 Trail Nodes + 1 Guide Node).

*GPS decision (5.1/5.2): ATGM336H (AT6558, multi-GNSS — GPS+BeiDou+GLONASS+Galileo+SBAS/GAGAN, <25 mA, better fix reliability under canopy/valley shadowing) not yet sourced from a confirmed in-stock India listing. NEO-6M above is the confirmed fallback. Both are drop-in identical for wiring/firmware (UART, NMEA0183, TinyGPS++) — pick based on availability.*

**Disqualified — do not reconsider:** SX1278-based "Ra-02" modules. Hardware ISM range is 410–525 MHz, physically cannot reach 865–867 MHz — band mismatch, not a performance trade-off.

### 5.3 SPI bus planning note (Guide Node)

Three SPI devices now: LoRa, display, microSD. Electrically fine (shared SCK/MOSI/MISO, separate CS lines) but plan pin mapping deliberately — one SPI bus with 3 CS lines, or split across the S3's two hardware SPI peripherals — don't wire ad hoc and debug contention later.

---

## 6. Wiring / interface reference — Layer 1

**ESP32 DevKit — Trail Node**

| Peripheral | Interface | Suggested pins |
|---|---|---|
| E220-900M22S (LLCC68) LoRa | SPI (VSPI) | SCK=18, MISO=19, MOSI=23, NSS=5, RESET=14, DIO1/IRQ=4, BUSY=27 |
| GPS | UART2 | RX=16, TX=17 |
| SOS button | Digital in, interrupt-on-falling | GPIO 0 or 34 (external pull-up) |
| Buzzer/LED | Digital out | GPIO 25, 26 |
| Battery sense | ADC | GPIO 35 (input-only, good for analog sense) |

**ESP32-S3 — Guide Node:** same SPI/UART pattern; remap to avoid bus conflicts per Section 5.3.

---

## 7. Communication protocol — Layer 1 base

### 7.1 Frame format

```
[msgType:1][srcId:1][destId:1][seq:1][ttl:1][payloadLen:1][payload...]
```
- `msgType`: `STATUS=0x01, POLL=0x02, SOS=0x04, ACK=0x05` *(0x06–0x08 reserved for Layer 2 — Section 12.3)*
- `srcId`/`destId`: 1 byte (0xFF = broadcast); Guide Node fixed at `0x01`
- `seq`: rolling per-source sequence number, for de-duplication
- `ttl`: hop budget, decremented per relay, dropped at 0 (start at 4 for ~10-person groups)

### 7.2 Payloads

| Type | Fields | Size |
|---|---|---|
| `STATUS` | lat (int32 ×1e6), lon (int32 ×1e6), pathState (1B), battery% (1B), timestamp (uint32) | 14 B |
| `POLL` | originId (1B), hopList (up to 8× node IDs) | 1–9 B |
| `SOS` | lat (int32), lon (int32), reasonCode (1B) | 9 B |
| `ACK` | ackedSrc (1B), ackedSeq (1B) | 2 B |

### 7.3 Routing/relay logic

- **De-dup cache**: rolling `(srcId, seq)` table, ~60 s window.
- **POLL cycle** (Guide-driven, default 5 min): randomized 50–300 ms backoff, own `STATUS` reply, re-broadcast `POLL` once if TTL remains.
- **STATUS propagation**: relayed once per node toward the Guide Node, TTL-bounded.
- **SOS**: bypasses polling — flooded immediately at max TTL, retransmitted every ~30 s until `ACK`'d.
- **Priority send queue**: `SOS > STATUS-relay > POLL-relay` *(extended in Section 12.3)*.

### 7.4 Airtime planning (BW=125kHz, CR=4/5, ~20-byte payload)

| SF | Approx ToA | Use |
|---|---|---|
| SF7 | ~40–50 ms | Default |
| SF9–10 | ~150–450 ms | Marginal link |
| SF12 | ~1.5–2 s | Worst-case fallback only |

---

## 8. Off-route (corridor) detection

```
for each fix (lat, lon):
    load preprocessed GPX track as ordered (lat, lon) waypoints
    min_dist = infinity
    for each consecutive waypoint pair (A, B):
        d = distance from point to segment A-B (projected, clamped to endpoints)
        min_dist = min(min_dist, d)
    pathState = OUT_PATH if min_dist > CORRIDOR_THRESHOLD else IN_PATH
```

Equirectangular approximation or haversine for point-to-point distance. Start with ±100 m threshold, tune from field data. Simplify the GPX track once at load (Douglas-Peucker) to keep the per-fix loop cheap.

---

## 9. Firmware architecture — Layer 1 (FreeRTOS tasks)

**Trail Node:** `GPSTask` · `RouteCheckTask` · `LoRaRxTask` · `LoRaTxTask` (priority queue) · `ProtocolTask` (state machine) · `UITask` (button/buzzer) · `PowerMgmtTask` (deep sleep scheduling)

**Guide Node adds:** `PollSchedulerTask` · `DisplayTask` · `LoggingTask` *(and `BeaconLocalizeTask` — Section 12.6)*

---

## 10. Power budget — Layer 1 (worked example, validate empirically)

| Component/state | Approx current |
|---|---|
| ESP32 active (LoRa+GPS, WiFi off) | 80–120 mA |
| ESP32 deep sleep | 10–150 µA |
| GPS acquiring/tracking | ATGM336H <25 mA / NEO-6M ~45 mA |
| LLCC68 TX @ ~20 dBm (burst) | ~120 mA |
| LLCC68 RX (continuous) | ~4.2 mA |
| LLCC68 sleep | ~1 µA |

Duty-cycle both GPS and radio — wake loosely synced to poll interval (~30 s active per 5-min cycle). A 3000 mAh cell should realistically clear 24 h+, likely multi-day at relaxed intervals — validate in Week 6.

---

## 11. Testing & validation — Layer 1

- [ ] Unit tests: NMEA parsing, corridor-check math
- [ ] Bench range test: log RSSI/SNR vs. distance (also seeds Layer 2 calibration)
- [ ] Obstructed range test
- [ ] Multi-hop relay test
- [ ] Collision/priority test (SOS through STATUS flood)
- [ ] Corridor deviation test
- [ ] Battery life test
- [ ] Weatherproofing check

---

# PART B — LAYER 2: GPS-LESS CHILD BEACON

## 12. Full specification

### 12.1 Design rationale

The Child Beacon has **no GPS chip at all** — GPS acquisition is one of the most power-hungry operations on a low-power board, and removing it also removes the largest single cost/power line item, letting the smallest, most battery-constrained device in the whole system (the one meant for a child) last the longest. Position is instead inferred entirely by the existing GPS-equipped Trail/Guide Nodes, using signal strength.

### 12.2 Bill of materials

| Component | Spec | Approx ₹ | Notes |
|---|---|---|---|
| MCU | Raspberry Pi Pico 2 W (RP2350, dual Cortex-M33/Hazard3, WiFi/BT via CYW43439, PIO) | 500–700 | PIO state machines can bit-bang the LoRa SPI/timing while a core sleeps between pings — genuinely lower duty-cycle draw than the same loop on an ESP32 |
| LoRa | Same **E220-900M22S** (LLCC68) as every other node | 299 | Keep identical system-wide |
| Antenna | **Ebyte TX900-FPC-4420** internal FPC, 860–940 MHz, IPEX, 3dBi claimed | 49 | Fully internal — no protruding whip on a child-worn device. Placement-sensitive: keep clear of battery/metal, range-test inside the actual enclosure, not on an open bench |
| Battery | Small Li-Po, 3.7V 500–1000 mAh (not an 18650 — too large for this form factor) | 200–300 | |
| Charge/protect | Small linear charger module (low current is fine here) | 40–60 | |
| Battery voltage sensing | Resistor divider into ADC | ~20 | |
| Power switch | Small slide/hard switch | 20–40 | |
| Feedback | Tactile SOS button + vibration motor (no display — nothing to read on a child device) | 60–100 | |
| Enclosure | Small sealed weatherproof case | 100–150 | |
| **Subtotal** | | **~1,290–1,750** | |

**Full system total (Layer 1 + Layer 2): ~₹6,950–9,580** for 3 Trail Nodes + 1 Guide Node + 1 Child Beacon.

### 12.3 Protocol extension

New message types (reserved header values `0x06`–`0x08`):

| Type | Fields | Size | Behavior |
|---|---|---|---|
| `BEACON = 0x06` | beaconId (1B), battery% (1B) | 2 B | Broadcast periodically by the Child Beacon (default 60–120 s interval). Not part of the mesh protocol otherwise — the beacon never relays anything |
| `BEACON_SOS = 0x07` | beaconId (1B), battery% (1B) | 2 B | Sent on the beacon's own SOS button press. Same flood priority as `SOS` |
| `RSSI_REPORT = 0x08` | beaconId (1B), hearerId (1B), hearerLat (int32), hearerLon (int32), rssi (int8), snr (int8), timestamp (uint32) | 15 B | Sent by any Trail/Guide Node that hears a `BEACON`/`BEACON_SOS` ping, relayed toward the Guide Node using the same relay/de-dup logic as `STATUS` |

**Updated priority queue:** `SOS / BEACON_SOS-relay > RSSI_REPORT-relay > STATUS-relay > POLL-relay`

### 12.4 Localization algorithm

**Step 1 — log-distance path-loss model** (calibrate yourself, per Section 12.5 — don't trust datasheet numbers):

`RSSI(d) = RSSI(d0) − 10·n·log10(d/d0)`

where `n` is the path-loss exponent (~2 in open ground, 2.7–4 in forested/hilly terrain).

**Step 2 — per-hearer distance estimate:** invert the calibrated model:

`d̂ = d0 · 10^((RSSI(d0) − RSSI_measured)/(10n))`

**Step 3 — position estimate:**
- **MVP: Weighted Centroid Localization (WCL).** Estimated position = weighted average of hearers' own GPS positions, weighted by `1/d̂²` (closer hearers count more). Simple, robust to noise, a few lines of code — build this first.
- **Stretch: trilateration with least-squares refinement**, using ≥3 non-collinear hearers, solving for the position best fitting all distance estimates simultaneously. With only 2 hearers, resolve the resulting two-point ambiguity using the constraint that the beacon should lie near the group's already-loaded GPX corridor — this specific disambiguation detail is worth writing into your report and patent disclosure as a distinguishing technical element.

**Step 4 — smoothing:** apply a simple moving average (or a basic Kalman filter if time allows) across successive beacon pings — meaningfully tightens the estimate over time even without more hearers.

**Set honest expectations, in the report too:** RSSI ranging over forest/mountain terrain typically carries ±20–50% distance error from multipath and foliage attenuation. Frame results as "approximate bearing and rough distance, sufficient to prioritize a search direction," not GPS-grade precision.

### 12.5 Calibration procedure (do this before trusting any position estimate)

1. With the actual E220-900M22S + TX900-FPC-4420 combo (in its final enclosure), walk a known-distance line — e.g. 25 m markers out to 300–500 m — with the beacon transmitting continuously.
2. At each of several fixed hearer positions (known GPS), log RSSI at each distance.
3. Fit the log-distance model via linear regression (log(d) vs. RSSI) to extract your own `n` and `RSSI(d0)`.
4. If time allows, repeat in both open ground and forested terrain and keep separate calibration curves — path loss differs enough between the two to matter.

### 12.6 Guide Node additions

New task: **`BeaconLocalizeTask`** — collects `RSSI_REPORT`s for a given `(beaconId, seq)` within a short aggregation window (e.g., 2–3 s after the first report received for that ping cycle — a simple timeout, not a complex sync mechanism), then runs the Step 3 algorithm and updates a beacon-position estimate. Add the estimate (and its rough error/confidence indicator) to the display's roster view, and log it to SD alongside regular STATUS/SOS events.

### 12.7 Firmware architecture — Child Beacon (Pico 2W)

- **`BeaconTxTask`** — wake on timer, send `BEACON` (id + battery%), sleep. Increase frequency to 15–30 s automatically after an SOS trigger.
- **`ButtonISR`** — SOS button press triggers immediate `BEACON_SOS` + a vibration pulse for local confirmation.
- **`PowerMgmtTask`** — aggressive RP2350 dormant/sleep between transmit cycles; use a PIO state machine to handle the LoRa module's SPI/interrupt timing so a core can stay asleep longer between events.
- Prototype in MicroPython for speed; port to the C SDK for the final build once the logic is validated — power efficiency matters a lot more here than on any other node.
- **Driver note:** most existing LLCC68/SX126x driver libraries target Arduino, not the Pico SDK — budget real time in Week 7 to port or adapt one rather than assuming a drop-in library exists.

### 12.8 Power budget — Child Beacon

| Component/state | Approx current |
|---|---|
| RP2350 active | Similar order to ESP32, verify empirically |
| RP2350 dormant/sleep | Sub-mA achievable with careful PIO offload |
| LLCC68 TX (brief burst, ~60–120 s interval) | ~120 mA burst, tiny duty cycle |
| LLCC68 sleep | ~1 µA |

No GPS line item at all — this is the entire point of the design, and it's what should let a much smaller battery (500–1000 mAh vs. the Trail Node's 2500–3500 mAh) still deliver multi-day life. Validate this claim in Week 10 field testing, don't assume it.

### 12.9 Testing & validation — Layer 2

- [ ] Simulator-based tuning first (see 12.10) before repeated field hikes
- [ ] Calibration walk completed, path-loss curve fitted (Section 12.5)
- [ ] WCL implemented, tested against beacon placed at several known points — report mean/median position error in meters, honestly
- [ ] Trilateration + corridor-disambiguation test (if attempted)
- [ ] `BEACON_SOS` flood-priority test — confirm it preempts routine traffic exactly like `SOS`
- [ ] Child Beacon battery life test under its own (different) duty cycle
- [ ] FPC antenna range-tested inside the final sealed enclosure, not on an open bench

### 12.10 Methodology tip — build a simulator before field-testing

Field-testing a multi-device mesh repeatedly outdoors doesn't scale well for one person. Build a small Python simulator: your real protocol logic (or a faithful port of it) driven over logged/synthetic RSSI data and a probabilistic path-loss channel model, so you can iterate on the localization algorithm's correctness in minutes, not weekends. Validate in simulation first, then confirm with real field trials — this will save you more time than anything else in Layer 2.

### 12.11 Secondary Layer 2 options (lower priority, only if time remains)

- Adaptive/priority poll intervals — off-route or low-battery nodes polled more often, in-path nodes less often
- Topology-aware relay selection instead of blind flooding — route around consistently weak links
- Basic on-device fall/immobility trigger (IMU) fused with off-route state to auto-escalate an SOS

---

## 13. Full week-by-week plan

| Week | Focus | Deliverable |
|---|---|---|
| 1 | Finalize open BOM decisions (GPS, display), order parts, set up toolchains, bring up bare LoRa link | Raw packets exchanged, ToA measured |
| 2 | Frame format encode/decode, de-dup cache, priority queue | Structured frames flowing between 2 nodes |
| 3 | GPS integration + corridor-check implementation | Working `IN_PATH`/`OUT_PATH` classifier |
| 4 | Full protocol: POLL/STATUS/ACK, Guide + 1 Trail Node | Guide Node sees live status |
| 5 | Add 2nd–3rd Trail Node, multi-hop relay, SOS flood+retry/ACK | 3-node mesh demo, SOS test passes |
| 6 | Guide Node display+logging, full Layer 1 integration test, range/battery characterization | **Layer 1 complete** |
| 7 | Child Beacon firmware bring-up (BEACON ping + sleep cycle); extend Trail/Guide firmware for RSSI_REPORT | Beacon transmitting, heard and reported |
| 8 | Calibration walk + path-loss model fitting; implement WCL on Guide Node | First position estimate produced |
| 9 | Build Python simulator, tune localization algorithm against logged/synthetic data | Algorithm validated in simulation |
| 10 | Field test at known points, measure real error, add smoothing filter | Documented, honest accuracy numbers |
| 11 | Secondary Layer 2 feature (Section 12.11) if time remains | Optional |
| 12 | Integration testing, report writing, provisional patent draft with IPR cell, viva prep | Final submission + filed provisional |

---

## 14. Full risk register

| Risk | Mitigation |
|---|---|
| Antenna/range shortfall (Layer 1) | Test early with the known-good SMA whip before blaming firmware |
| GPS cold-fix delays | Test outdoors from Week 3; keep GPS warm between cycles |
| SPI bus contention (Guide Node) | Deliberate pin/peripheral planning, test in Week 6 |
| Packet collisions as node count grows | Randomized backoff already in protocol; keep ≤4 hops, ≤5 nodes |
| Battery life shorter than hoped | Measure early, duty-cycle aggressively |
| RSSI noise/multipath causing large position errors | Calibrate per-terrain, apply smoothing, report honest error bars rather than overclaiming accuracy |
| No ready-made LLCC68 driver for Pico SDK | Budget real porting time in Week 7, don't assume a drop-in library |
| Child Beacon battery too small for target life | Test early (Week 7–8), size up the cell if numbers don't hold |
| Guide Node aggregation window timing (when to "close" RSSI collection for a ping cycle) | Simple fixed timeout (2–3 s) is sufficient — don't over-engineer synchronization |

---

## 15. Patent filing plan — India (provisional route)

1. File a **provisional specification** (Form 1 + Form 2) once the Layer 2 mechanism is built and clearly described.
2. 12 months to file the **complete specification** — aligns with end-of-semester timing.
3. **Automatic publication 18 months after filing**, regardless of examination outcome — satisfies "filed/published" on its own. Form 9 gets early publication (~1 month) for a fee.
4. **Examination (Form 18)** is optional — skip if grant isn't the goal.
5. Route claims through your college's IPR cell / patent agent, with Section 12 (narrow inventive combination) and Section 2 (prior art) as their starting material. Don't draft claims yourself.
6. Do an informal novelty check yourself (Google Patents, IP India public search) before filing anyway.
7. *Not legal advice — a roadmap for the conversation with your IPR cell/patent agent, not a substitute for one.*

---

## 16. Report/viva structure

1. Problem statement & motivation
2. Literature review (Section 2)
3. Gap analysis → your specific contribution
4. System architecture (Section 3)
5. Layer 1 protocol design (Section 7)
6. **Core contribution deep-dive:** RSSI localization algorithm, calibration methodology, honest error bars (Section 12)
7. Implementation details per device
8. Testing results (Sections 11 & 12.9)
9. Limitations & future work (relay/basecamp tiers, secondary Layer 2 options, satellite escalation)
10. Patent filing status/appendix

---

## 17. Open decisions to resolve before/during Week 1

- [ ] GPS: confirm ATGM336H stock/price, or default to NEO-6M (already confirmed in stock)
- [ ] Guide Node display: e-ink (power-efficient, recommended) vs. SPI TFT (readability, continuous power draw) — pick and update Section 10
- [ ] Add battery voltage sensing + hard power switch to all node BOMs (now included above — confirm on ordering)
- [ ] Confirm SMA whip antenna supplier/exact part for Trail/Guide Nodes
- [ ] SPI bus pin plan for Guide Node's 3 SPI devices
- [ ] Source a Pico SDK-compatible LLCC68/SX126x driver, or budget porting time
