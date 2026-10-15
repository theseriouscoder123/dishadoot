# DishaDoot — leader's phone app

Flutter app that links to the **Guide node** over BLE. The Guide is the only
thing the phone ever talks to; trail nodes are reached through the mesh, never
directly. Losing the phone does not stop a trek — the Guide keeps polling,
logging to SD and lighting its own display on its own.

```bash
cd app
flutter run
```

Android only (the demo target). Build a debug APK with `flutter build apk --debug`.

**No hardware?** On the connect screen, tap **Run the simulator instead**. It
is a simulated Guide plus four trail nodes, behind the same interface as the
real Bluetooth link. A blue banner stays on every screen while it runs.

## Layout

| Path | What it holds |
| --- | --- |
| `lib/ble/protocol.dart` | The wire contract: UUIDs, command encoders, packet decoders. Twin of the BLE section in `GuideNode.ino`. |
| `lib/ble/transport.dart` | `GuideTransport`, the four operations the app needs from a Guide, and its Bluetooth implementation. |
| `lib/ble/guide_link.dart` | Connection lifecycle, MTU, notifications, log streaming, trail upload. One `ChangeNotifier`, one Guide. |
| `lib/sim/sim_guide.dart` | The simulator: a Guide and its nodes modelled on the firmware's behaviour, speaking the same bytes. |
| `lib/geo/geo.dart` | Line-for-line port of `corridor.cpp`: projection, distance to trail, hysteresis. |
| `lib/trails/` | GPX parsing, Douglas-Peucker simplification, the packed wire form and its CRC id, the trail library. |
| `lib/screens/` | Connect gate, Setup (the first tab), Trek dashboard, Map, Log, trek summary. |
| `lib/trek/` | Hiker names, the summary maths, the alert siren, and the phone's cache of downloaded trek logs. |
| `lib/widgets/` | Node card, SOS banner, node controls, trail section, simulator controls, the brand mark. |
| `lib/theme.dart` | The palette and the type. |
| `assets/brand/` | The emblem (`branding/dishadoot-emblem.png`) and the wordmark, cut out of `branding/dishadoot-logo.png`. |
| `assets/fonts/` | Inter, bundled. |
| `tool/make_bundled_gpx.dart` | Regenerates `assets/trails/*.gpx`. |

## Look

Dark on purpose: the leader reads this outdoors, at dusk, and a white screen
both blinds them and costs battery. The hues come from the DishaDoot emblem --
deep temple navy behind, the glowing mint of the mesh links for "on the
corridor", the wings' gold for "drifting", red for SOS. Every colour that
carries text clears **4.5:1** against all three backgrounds, and the state
colours stay separable by hue as well as by brightness, so a green/red
confusion does not cost a reading. The one place the brand yields to legibility
is the SOS banner, whose fill is deeper than `TrekColors.sos` because white
text sits on it.

The type is **Inter**, bundled as four weights rather than fetched: an app
whose whole claim is that it works where there is no network cannot have a font
that needs one. For the same reason the emblem ships as two files -- a 192 px
mark for app bars and a 505 px one for the connect screen -- so a title bar
does not decode a large image on every frame. The wordmark is gold-on-cream
artwork, so wherever it appears it is given its own cream panel instead of
being dropped on the dark field, where the blue half of "DishaDoot" would all
but vanish.

## Tests

`flutter test` runs everything with no hardware attached:

| Suite | Covers |
| --- | --- |
| `protocol_test.dart` | Every BLE encoder and decoder, byte by byte. |
| `trails_test.dart` | GPX import, simplification, quantisation, CRC. Pins the compiled-trail ids the firmware test also pins. |
| `sim_test.dart` | The simulator driven by real command bytes: corridor hysteresis, SOS lifecycle, walking speed over a lossy link, trek numbers, per-trek log files, trail upload over a lossy link, a corrupted upload being refused. Several are regression tests for bugs found on hardware. |
| `trek_summary_test.dart` | The summary against a log worked out by hand, restarts, old logs, and an end-to-end simulated trek. |
| `screens_test.dart` | The real screens driven by the simulator: SOS banner, the log list, dragging the poll slider through roster updates, Start trek from Setup, map. |

`screens_test.dart` exists because of a bug unit tests could not catch. Every
screen was built as a `const` widget and read `GuideLink` without listening to
it. Flutter never rebuilds an identical const widget, so the SOS banner never
appeared and the Log tab looked dead. Each screen now listens for itself.

## A trek, start to finish

The app is in charge until Start trek. Before it, nothing moves: hikers stand
at the trailhead, nothing goes to the SD card except an SOS, and the Guide's
display shows an idle screen (no phone) or **Setup mode** (phone linked) rather
than the roster. SOS works at all times.

1. **Plan (Setup).** Pick a trail. The bundled real ones (Sinhagad, Torna,
   Visapur) come from OpenStreetMap hiking-route relations and are credited on
   the trail sheet. Or import a GPX.
2. **Check in (Setup).** Tick the boxes handed out and write who is carrying
   each. Names stay on the phone and never go over the mesh: the Guide only
   ever sees ids.
3. **Speed (Setup, simulation).** One speed for everyone, **Spread out** (each
   hiker a visibly different speed around it), or tap a hiker's speed to set
   theirs alone. Each node reports the speed it is actually walking at; until it
   matches, the app shows a spinner and the Guide keeps resending.
4. **Pre-flight (Start trek, pinned to the bottom of Setup).** A headcount from
   the roster: does everyone have the trail, has everyone reported, has every
   speed landed, is anyone unnamed, on low battery, or with an SOS still open?
   Nothing blocks the start, but every problem is named first.
5. **Live (Trek tab, switched to automatically).** Hikers set off from the
   trailhead and stop at the end. Setup is **locked** until the trek ends; the
   Guide refuses the commands too. Off-trail drift is only offered now.
   **Pause** stops everyone where they stand and stops the trek clock (the
   Guide's header turns amber and flashes PAUSED); **Resume** carries on. The
   trek is still running while paused: setup stays locked, and polling,
   logging and SOS carry on. Paused time is left out of the summary's duration.
   While a trek runs the screen is kept awake, an SOS **vibrates and sounds
   every two seconds** until the leader silences it (a banner button) or it
   clears, a new off-trail or lost-contact alert gets a single buzz, and the
   **map takes itself to whoever is in trouble** until the leader pans away.
   **"Help is on the way"** on the SOS banner tells that hiker's own node, so
   the light and buzzer in their hand change: being heard by a person is not
   the same as being acknowledged by a radio. Nothing heard from someone for
   three polls running raises a **lost-contact** alert of its own -- silence
   is the shape a fall makes from the Guide's side. Each hiker
   card shows how far **behind or ahead of the leader** they are, measured
   along the trail, and the Trek header shows the group's spread.
6. **Debrief (End trek → trek complete → summary).** Ending shows a *Trek
   complete* screen on the phone and on the Guide's display: sunrise, a flag
   on the summit, fireworks, and the time on the trail, how many reached the
   end, and SOS / off-trail alerts. "Everyone reached the end" is only said
   when it is true. **Full summary** pulls *that trek's* file from the
   Guide, with a progress bar, and works out per hiker: time off trail and how
   many times, SOS incidents (retries count once), longest silence, distance,
   battery used, weakest signal. A finished trek is kept on the phone, so it
   reopens instantly. It can be shared as text or CSV.

Every trek is its own file on the card, `/treks/t00007.csv`, whose first line
is `#trek,<no>,<unix>,<startMs>,<trailId>,<trailName>`. The phone sends its
clock with Start trek, so the summary carries a real date even though the Guide
has none. An SOS between treks goes to `t00000.csv`. The Log tab lists the
files, deletes one, or clears the card (not while a trek runs).

## Trails: from GPX to every node

```
GPX file ─▶ parse ─▶ drop stationary fixes ─▶ Douglas-Peucker (5 m)
        ─▶ quantise to whole metres ─▶ CRC-32 id ─▶ BLE upload to the Guide
        ─▶ Guide verifies the CRC ─▶ carousel over the mesh ─▶ each node verifies,
           stores it in flash, and reports the id in every STATUS
```

- **Simplification.** A recording logs about one point a second. Douglas-Peucker
  keeps only the points needed to stay within 5 m of the original line, and
  loosens the tolerance if the result is still over the 200-point limit. The
  bundled synthetic recording goes from 2,401 points to 163, with a worst error
  of 5.46 m. That is 28 mesh frames, against a 100 m corridor.
- **Quantisation.** Points are stored as whole metres east and north of the first
  point: 4 bytes a point, and 6 points to a 32-byte mesh frame. The rounding costs
  at most 0.71 m.
- **Identity.** A trail's id is the CRC-32 of its packed bytes. Nodes report the
  id they are checking against, so the Guide, and the map's "3/3 synced" chip,
  can tell when the group disagrees about where the path is. The Dart and C++
  encoders pin the same three ids in their tests, so a one-byte disagreement
  between them fails a build.
- **Distribution.** The Guide repeats BEGIN and every chunk until every node that
  is reporting in holds the trail. It sends one frame every 150 ms, and only while
  its TX queue is at most half full, so a trail never delays a STATUS or an SOS.
  A node that goes quiet stops the carousel instead of holding it open; it still
  shows as unsynced.

The three compiled-in trails are bundled as GPX copies and load *exact*, not
simplified. Ridge Line is eleven collinear points that Douglas-Peucker would
collapse to two, and then its id would no longer match the copy already on
every node. Selecting one of those sends a one-byte index, not an upload.

## BLE contract

Advertised as **`DishaDoot`**, service `a1b2c000-5f6e-4d3c-8b9a-0f1e2d3c4b5a`.

| Characteristic | UUID suffix | Properties |
| --- | --- | --- |
| Config | `…c001` | Write (commands in), Read (trail list out) |
| Roster | `…c002` | Read, Notify (~1 Hz) |
| Log | `…c003` | Read, Notify (chunked CSV) |

### Commands, written to Config

| Byte 0 | Payload | Meaning |
| --- | --- | --- |
| `0x01` | `[index]` | Select trail (`0xFE` = the uploaded one); broadcast to every node |
| `0x02` | `[unixSeconds:u32]` (optional) | Start trek; the time goes into the trek's file |
| `0x03` | — | Stop trek |
| `0x04` | `[nodeId][int16 LE metres]` | Push one node laterally off the corridor (simulation) |
| `0x05` | `[uint16 LE seconds]` | Poll interval, minimum 2 s |
| `0x06` | — | Dismiss SOS on the Guide |
| `0x07` | `[trekNo:u16]` | Stream that trek's file back over the Log characteristic (no number: the latest) |
| `0x08` | `[id]…` | Trek roster; **empty list = accept anyone** |
| `0x09` | `[nodeId \| 0xFF][tenths m/s]` | Walking speed (simulation) |
| `0x0A` | `[id:u32][count:u16][lat7:i32][lon7:i32][nameLen][name]` | Trail upload: begin |
| `0x0B` | `[id:u32][start:u16][n][n × (x:i16, y:i16)]` | Trail upload: points |
| `0x0C` | `[id:u32]` | Trail upload: commit. Applied only if the CRC matches |
| `0x0D` | — | List the trek files on the card |
| `0x0E` | `[trekNo:u16]` | Delete one trek's file; `0xFFFF` clears the card |
| `0x0F` | `[1 = pause, 0 = resume]` | Pause or resume the running trek |
| `0x10` | `[nodeId][1 = coming]` | Tell that hiker's node help is on the way |
| `0x11` | — | Read the mesh counters |

The Guide applies commands on its loop task, not in the BLE callback, so a
phone write can never change the trail while the loop is measuring a node
against it.

### Trail list, read from Config

`[ver=1][count]` then per trail `[index][lengthMetres:u16 LE][nameLen][name]`.
The uploaded trail, if any, appears with index `0xFE`.

### Roster notification (v4)

`[4][flags][trailIndex][pollSeconds][activeTrailId:u32 LE][trekNo:u16 LE][trekSeconds:u32 LE][count]`
then 17 bytes per node:

```
[id][flags][battery%][rssi:i8][ageSeconds:u16 LE][lat:i32 LE][lon:i32 LE]
[speedTenths][wantSpeedTenths][walk]
```

`speedTenths` is what the node reports; `wantSpeedTenths` what the leader asked
for. Walk bits: `0x01` walking, `0x02` reached the end of the trail, `0x04` the
node has confirmed it was told help is coming. Header
flags: `0x01` trek running, `0x02` SD mounted, `0x04` handing a trail out,
`0x08` paused. `trekSeconds` is time on the trail by the Guide's clock with
pauses left out; the app's trek clock runs from it. The decoder still reads v1,
v2 (14-byte entries, no speed) and v3 (no trek clock).

Latitude and longitude are degrees × 1e6. Node flags:

| Bit | Meaning |
| --- | --- |
| `0x01` | outside the corridor |
| `0x02` | SOS open |
| `0x04` | stale — no contact for over 30 s |
| `0x08` | this is the Guide itself |
| `0x10` | enrolled on the trek list |
| `0x20` | on the list but has **never** reported in |
| `0x40` | holds the Guide's active trail |
| `0x80` | **lost contact** — nothing heard for three polls running |

`0x04` and `0x20` are deliberately separate. A node that has gone quiet
mid-trek is a possible emergency; a node that never booted is a kit problem at
the trailhead. Merging them would hide whichever one the leader needed.

### Log characteristic

| First byte | Rest | Meaning |
| --- | --- | --- |
| `0xA2` | `[trekNo:u16][size:u32]` | A download begins; size 0 = no such file |
| `0xA1` | up to 180 bytes | A chunk of CSV |
| `0xA0` | — | Download finished |
| `0xA3` | `[trekNo:u16][size:u32][unix:u32][trailId:u32][flags][nameLen][name]` | One file, answering `0x0D`; flags bit0 = trek still running |
| `0xA4` | `[usedKB:u32][totalKB:u32]` | End of the list, with card usage |
| `0xA5` | `[ver=2]` then 14 × u32, then a NUL-terminated radio name | Mesh counters, answering `0x11`. The last two u32s are the airtime in microseconds of one POLL and one STATUS, as the Guide's own radio reports them. A `ver=1` Guide sends only the first 12 and no name; the app reads it and says it does not know. |

The Guide sends one notification per loop pass rather than blocking, so the
mesh keeps polling during a download. Rows logged while the phone reads that
same file are held in RAM and appended when it finishes.

## Mesh additions (Guide ↔ nodes)

| Frame | Layout |
| --- | --- |
| CONFIG `TRAIL_BEGIN` (`0x04`) | `[id:u32][count:u16][lat7:i32][lon7:i32]` |
| CONFIG `HELP_COMING` (`0x06`) | `[1 = coming]`, unicast. The node answers with a heartbeat on its LED and buzzer, and sets bit2 of its STATUS pathState. |
| CONFIG `TRAIL_CHUNK` (`0x05`) | `[id:u32][start:u16][n][n × (x:i16, y:i16)]`, up to 6 points |
| STATUS | 20 bytes: the old 14, then `[trailId:u32][speedTenths][walk]`. The Guide compares the speed with what the leader asked for and resends `SET_SPEED` (at most every 1.5 s) until they agree. |
| POLL | 6 bytes: `[origin][nextPollS:u16][flags][trekNo:u16]`. flags bit0 means a trek is running: how nodes learn when to set off and when to stop; bit1 means it is paused and everyone stands still. A new `trekNo` sends a node back to the trailhead first, so one that missed the start broadcast, or finished the last trek at the far end, still lines up and walks. |
| SD log | `SILENT` / `HEARD` rows when a node stops and resumes reporting, `HELP_COMING` when the leader answers an SOS, `TREK_START` / `TREK_PAUSE` / `TREK_RESUME` / `TREK_END` rows (pathState holds the trail id), and `CORRIDOR` rows for the Guide itself. |

While a trek runs the Guide refuses set-trail, set-group and trail upload
and log deletion (`0x01`, `0x08`, `0x0A`–`0x0C`, `0x0E`), and a second Start is ignored rather than
sending everyone back to the trailhead.

## MTU

The **Mesh** panel on Setup reads those counters on demand: frames received,
delivered, relayed onward, duplicates suppressed, send failures, queue drops,
malformed frames, polls sent, rows logged and free memory. Relays and
suppressed duplicates are what distinguish a mesh from four nodes shouting at
one box. (The in-app simulator models no relays, so it honestly reports zero
for those two rather than inventing traffic.)

If Bluetooth drops, the app **reconnects by itself**, backing off from 2 s to
15 s and saying which try it is on; the trek carries on regardless, because it
runs on the Guide.

**The poll slider will not offer what the radio cannot deliver.** A poll round
is the Guide's POLL plus one STATUS back from every node, and the air is busy
for exactly that long -- so the floor under the interval is a property of the
radio and the size of the group, not a number anyone gets to choose. The Guide
reports what a POLL and a STATUS cost it; the app adds 50% for relays, retries
and jitter, and clamps the slider there, saying why. On ESP-NOW a packet is gone
in about a millisecond and the floor stays at the old 2 s. On LoRa at SF10 with
seven hikers it is five seconds, and the 2 s the app used to offer would have
quietly missed most of its polls. Nothing had to be hard-coded for that: the
answer follows the radio, so it stays right when the radio changes.

A full roster is `15 + 17 × 7 = 134` bytes, and a log chunk is 181. The BLE
default MTU of 23 carries neither. The app requests 512 on connect. The Trek
screen shows the MTU that was actually negotiated and warns if a roster packet
arrives clipped. If that warning appears, reconnect: a silently truncated
roster looks exactly like nodes that have dropped off the mesh.

## Permissions

`flutter_blue_plus` requests `BLUETOOTH_SCAN` / `BLUETOOTH_CONNECT` itself, so
there is no separate permissions package. The manifest declares
`neverForLocation` on the scan permission, which is what lets the app ask for
Bluetooth without also asking for the user's location. Devices on Android 11
and older fall back to `ACCESS_FINE_LOCATION`, capped at `maxSdkVersion="30"`.
