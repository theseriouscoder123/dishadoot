# Offline Group-Safety Mesh — Development Plan (Phases 1–3)
### Layer 1 build-out. Phase 4+ (Layer 2) to be detailed in a later pass.

---

## How to read this plan

- Phases 1–3 take Layer 1 from zero to fully validated, folding in every agreed software improvement at the point it naturally belongs.
- Phase 4+ is a placeholder only — Layer 2 (Child Beacon, RSSI localization) and the BLE sync feature will be phased out in detail later.
- Hardware additions (IMU, solar) are accepted but deliberately kept **out** of Phases 1–3 — see Future Scope at the end.
- Roughly maps to the original Week 1–6 plan, but organized by dependency/deliverable rather than fixed calendar weeks — adjust timing as needed.

---

## Phase 1 — Radio Foundation + Frame Format

**Goal:** two nodes exchanging structured, de-duplicated packets over a validated RF link.

- [ ] Finalize BOM: antenna = SMA-IPEX pigtail (₹45) + 868MHz SMA whip (₹61), ~₹106/node
- [ ] Order parts, set up toolchains (ESP32/ESP32-S3 build environment, LoRa driver)
- [ ] Bring up bare LoRa link between 2 nodes on IN865 channel plan (865.0625 / 865.4025 / 865.9850 MHz)
- [ ] Measure raw Time-on-Air at SF7/SF8
- [ ] Implement frame format: `[msgType][srcId][destId][seq][ttl][payloadLen][payload]`
- [ ] Implement de-dup cache (rolling `(srcId, seq)`, ~60s window)
- [ ] Implement priority send queue (`SOS > STATUS-relay > POLL-relay`)
- [ ] **New:** Build passive RSSI/SNR logging into the RX path from day one — log every received packet to serial/SD, not just during dedicated range tests. This seeds Layer 2 calibration data for free as Phase 1–3 testing accumulates.

**Exit criteria:** structured frames flowing reliably between 2 nodes; RSSI/SNR log file growing from routine bench testing.

---

## Phase 2 — GPS, Corridor Logic, Full Mesh Protocol

**Goal:** 3-node mesh with live GPS, route awareness, and working SOS — the functional core of Layer 1.

### GPS integration
- [ ] Wire and bring up GPS (NEO-6M), NMEA parsing via TinyGPS++
- [ ] **New:** Add GPS fix quality gating — don't trust/report a fix below a minimum satellite count or above a max HDOP threshold. Protects both the corridor check and STATUS broadcasts from canopy-degraded fixes.

### Corridor (route-deviation) detection
- [ ] Implement point-to-segment distance check against loaded/simplified GPX track
- [ ] **New:** Add hysteresis instead of a single threshold — e.g. flag `OUT_PATH` at 100m, only clear back to `IN_PATH` at 80m. Prevents flicker/spurious alerts from GPS jitter at the boundary

### Full protocol
- [ ] Implement `POLL`/`STATUS`/`ACK` cycle, Guide + 1 Trail Node
- [ ] **New:** Add "next poll in N seconds" field to `POLL` so Trail Nodes can deep-sleep for most of the interval instead of holding RX open the whole cycle — primary power-budget improvement for this phase
- [ ] Add 2nd–3rd Trail Node, multi-hop relay via TTL
- [ ] Implement SOS flood + retry/ACK (bypasses polling, max TTL, ~30s retransmit)
- [ ] **New:** Add store-and-forward for `STATUS` relay — bounded hold-and-retry-once on the next cycle if a relay opportunity is missed (e.g. node behind a ridge), instead of silently dropping it
- [ ] **New:** Add three-state SOS feedback on the originating node — distinct buzzer/LED patterns for *sending → relayed-unconfirmed → ACK'd-by-Guide*, so the person who pressed the button knows it's actually getting through

**Exit criteria:** 3-node mesh demo; SOS test passes with retry/ACK and visible feedback states; corridor flag fires correctly and doesn't flicker; collision/priority test (SOS through a STATUS flood) passes.

---

## Phase 3 — Guide Node Integration + Layer 1 Validation

**Goal:** full system integrated, characterized, and confirmed reliable — Layer 1 complete.

- [ ] Guide Node display integration (SPI TFT, per your BOM decision)
- [ ] Guide Node SD logging (STATUS/SOS events, CSV/JSON-lines)
- [ ] Execute SPI bus pin plan (LoRa / display / SD — deliberate CS-line or dual-peripheral split, no ad hoc wiring)
- [ ] Full system integration test, all nodes together
- [ ] Range/battery characterization:
  - [ ] Bench range test, line-of-sight, RSSI/SNR vs. distance
  - [ ] Obstructed range test (trees/building corner)
  - [ ] Battery life test — full duty-cycle run, measure real hours per charge; validate against the time-synced-wake improvement from Phase 2
  - [ ] Weatherproofing check (enclosure seal, antenna/button feedthroughs) — note: current BOM is bench-prototype grade, not sealed for field use
- [ ] Update power budget table with actual TFT backlight draw (not the e-ink estimate from the original plan)
- [ ] Unit tests: NMEA parsing, corridor-check math against hand-calculated points

**Exit criteria:** Layer 1 complete — matches the original plan's Week 6 milestone, with all software improvements from Phases 1–2 integrated and validated, not bolted on afterward.

---

## Phase 4+ — Not detailed yet

To be planned in a later pass. Known scope going in:

- Child Beacon firmware bring-up (`BEACON`/`BEACON_SOS`/`RSSI_REPORT` protocol extension)
- Calibration walk + path-loss model fitting
- Localization algorithm — WCL first, with:
  - SNR-weighted confidence (not distance-only weighting)
  - Outlier rejection before averaging
  - Kalman filter prioritized over simple moving-average smoothing (also yields a velocity estimate)
  - GDOP-informed confidence/error indicator (hearer count + geometric spread + residual fit), not just a rough number
- Trilateration stretch goal + corridor-disambiguation for the 2-hearer case
- Python simulator for offline algorithm tuning before field trials
- Field testing, honest error-bar reporting
- BLE opportunistic sync (Guide Node → phone) — pushes the SD log (SOS events, final beacon positions, off-route history) whenever back in range; software-only, no new hardware; partially closes the "outside-world escalation" gap prior art leaves unbuilt, framed honestly as opportunistic/non-real-time

---

## Future Scope (hardware — accepted, deliberately deferred)

Not part of Phases 1–3. Revisit once Layer 1 + Layer 2 core are working and time/budget remain.

- **IMU (MPU6050 or similar, ~₹80–150):** fall/immobility detection, fused with off-route state to auto-escalate SOS. Cheap, low integration effort (I2C), and arguably higher real safety value than the RSSI work alone — worth prioritizing over other stretch goals if time allows.
- **Solar trickle panel on the Guide Node (~₹200–400):** only worth adding if Phase 3's real battery-life numbers fall short of the multi-day target — don't add speculatively before that data exists.

**Considered but not committed (kept for reference, not accepted yet):**
- Barometric altimeter (BMP280/BME280) — would improve elevation accuracy for the corridor check on switchback trails; not yet agreed, revisit if canopy/GPS-altitude issues show up in real testing.
- Satellite SOS uplink — explicitly out of scope (hardware constraint list + cost/complexity for a semester project); stays documented as future work only, not something to build.
