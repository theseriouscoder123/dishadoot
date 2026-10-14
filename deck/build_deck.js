// Builds the DishaDoot mid-semester assessment deck.
// Structure follows the eight EDI assessment parameters, in order.
const pptxgen = require('pptxgenjs');
const path = require('path');

const pres = new pptxgen();
pres.layout = 'LAYOUT_WIDE'; // 13.3 x 7.5 in
pres.author = 'DishaDoot';
pres.title = 'DishaDoot - Offline Group-Safety Mesh for Hikers';

// ---- palette, taken from the logo
const INK = '10262F'; // near-black teal, body text on light slides
const DEEP = '08303F'; // dark slide background
const TEAL = '0B5A78';
const SEA = '2E8B6F';
const GOLD = 'C9962E';
const GREY = '5A6E77';
const PAPER = 'FFFFFF';
const MIST = 'F1F5F6'; // card tint on light slides
const DEEPCARD = '0E3E50'; // card tint on dark slides
const RED = 'B23A3A';

const H = 'Cambria'; // headings
const B = 'Calibri'; // body

const LOGO = path.resolve(__dirname, '..', 'app', 'branding', 'dishadoot-logo.png');

// ---- helpers -------------------------------------------------------------

function darkSlide() {
  const s = pres.addSlide();
  s.background = { color: DEEP };
  return s;
}

function lightSlide(title, kicker) {
  const s = pres.addSlide();
  s.background = { color: PAPER };
  if (kicker) {
    s.addText(kicker.toUpperCase(), {
      x: 0.6, y: 0.34, w: 9, h: 0.26, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 11, bold: true, color: GOLD, charSpacing: 2,
    });
  }
  s.addText(title, {
    x: 0.6, y: kicker ? 0.62 : 0.5, w: 12.1, h: 0.75, isTextBox: true, margin: 0,
    fontFace: H, fontSize: 32, bold: true, color: INK,
  });
  return s;
}

// A rounded card with a tinted fill; returns nothing, draws in place.
function card(s, { x, y, w, h, fill = MIST, line = null }) {
  s.addShape(pres.ShapeType.roundRect, {
    x, y, w, h, rectRadius: 0.08,
    fill: { color: fill },
    line: line ? { color: line, width: 1 } : { type: 'none' },
  });
}

// An icon-style gold disc with a short label inside, used for numbering.
function disc(s, { x, y, d = 0.42, text, fill = GOLD, color = '10262F' }) {
  s.addShape(pres.ShapeType.ellipse, { x, y, w: d, h: d, fill: { color }, line: { type: 'none' } });
  s.addShape(pres.ShapeType.ellipse, { x, y, w: d, h: d, fill: { color: fill }, line: { type: 'none' } });
  s.addText(text, {
    x, y, w: d, h: d, isTextBox: true, margin: 0, align: 'center', valign: 'middle',
    fontFace: B, fontSize: 13, bold: true, color: '10262F',
  });
}

function bullets(s, items, opts = {}) {
  const lines = items.map((t, i) => ({
    text: t,
    options: { bullet: true, breakLine: i !== items.length - 1 },
  }));
  s.addText(lines, {
    x: 0.6, y: 1.6, w: 6.1, h: 4.6, isTextBox: true, margin: 0,
    fontFace: B, fontSize: 15, color: INK, lineSpacingMultiple: 1.15,
    paraSpaceAfter: 8, ...opts,
  });
}

// Simple two-column table, drawn as text rows (keeps full control of type).
function table(s, { x, y, w, rows, colW, headFill = TEAL, rowH = 0.42, fontSize = 13 }) {
  let cy = y;
  rows.forEach((r, ri) => {
    const isHead = ri === 0;
    s.addShape(pres.ShapeType.rect, {
      x, y: cy, w, h: rowH,
      fill: { color: isHead ? headFill : ri % 2 ? PAPER : MIST },
      line: { type: 'none' },
    });
    let cx = x;
    r.forEach((cell, ci) => {
      s.addText(String(cell), {
        x: cx + 0.12, y: cy, w: colW[ci] - 0.24, h: rowH, isTextBox: true, margin: 0,
        valign: 'middle', fontFace: B, fontSize: isHead ? fontSize - 1 : fontSize,
        bold: isHead, color: isHead ? PAPER : INK,
      });
      cx += colW[ci];
    });
    cy += rowH;
  });
  return cy;
}

// ---- 1. title ------------------------------------------------------------

{
  const s = darkSlide();
  // The artwork carries its own cream field, so it gets a cream panel that
  // runs to the slide edges rather than floating as a pasted square.
  s.addShape(pres.ShapeType.rect, {
    x: 0, y: 0, w: 6.45, h: 7.5,
    fill: { color: 'FBF5E6' }, line: { type: 'none' },
  });
  s.addImage({ path: LOGO, x: 0.42, y: 0.95, w: 5.6, h: 5.6 });

  s.addText('DishaDoot', {
    x: 6.95, y: 1.85, w: 5.9, h: 1.0, isTextBox: true, margin: 0,
    fontFace: H, fontSize: 54, bold: true, color: PAPER,
  });
  s.addText('An offline group-safety mesh for hiking groups', {
    x: 6.95, y: 2.85, w: 5.9, h: 0.5, isTextBox: true, margin: 0,
    fontFace: B, fontSize: 18, color: GOLD,
  });
  s.addText(
    'Every member located, every alert delivered, and a record of the whole trek — ' +
    'with no cellular network, no satellite subscription and no infrastructure on the hill.',
    {
      x: 6.95, y: 3.45, w: 5.85, h: 1.0, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 13.5, color: 'C9D6DB', lineSpacingMultiple: 1.2,
    },
  );

  s.addText('Mid-semester assessment  ·  EDI  ·  Semester V', {
    x: 6.95, y: 4.6, w: 5.85, h: 0.3, isTextBox: true, margin: 0,
    fontFace: B, fontSize: 12, bold: true, color: SEA,
  });
  s.addText(
    [
      { text: 'Team: ', options: { bold: true, breakLine: false } },
      { text: '[TEAM MEMBER NAMES — roll numbers]', options: { breakLine: true } },
      { text: 'Guide: ', options: { bold: true, breakLine: false } },
      { text: '[GUIDE NAME]', options: { breakLine: true } },
      { text: '[DEPARTMENT, COLLEGE]', options: {} },
    ],
    {
      x: 6.95, y: 5.0, w: 5.85, h: 1.2, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 13, color: 'DCE6EA', lineSpacingMultiple: 1.25,
    },
  );
  s.addNotes(
    'DishaDoot: disha = direction, doot = messenger. The project is a radio mesh that keeps a ' +
    'hiking group accounted for where there is no phone signal. Introduce the team and the guide, ' +
    'then move to the problem.',
  );
}

// ---- 2. problem definition ----------------------------------------------

{
  const s = lightSlide('A group goes quiet the moment the signal does', 'Parameter 1 · Problem definition');
  const items = [
    ['Coverage ends where the trek begins', 'Ridges, valleys and forest cover have no cellular service. Every phone-based tracking app stops working at exactly the point the group becomes hard to manage.'],
    ['A group strings out over kilometres', 'Fast and slow walkers separate within the first hour. The leader at the front cannot see the back of the group, and shouting does not carry.'],
    ['Nobody notices absence quickly', 'A missing member is usually discovered at the next rest stop — often 30 to 60 minutes after they were last seen, and a long way back down the trail.'],
    ['Wrong turns look exactly like normal walking', 'A member who takes a side trail feels fine and keeps moving. Distance from the group grows silently, in the wrong direction.'],
    ['An emergency has no way to travel', 'A twisted ankle out of earshot has no channel at all: no signal to call, and no line of sight to wave.'],
  ];
  let y = 1.55;
  items.forEach((it, i) => {
    disc(s, { x: 0.6, y: y + 0.04, text: String(i + 1) });
    s.addText(it[0], {
      x: 1.2, y, w: 11.4, h: 0.3, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 15, bold: true, color: TEAL,
    });
    s.addText(it[1], {
      x: 1.2, y: y + 0.3, w: 11.4, h: 0.55, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 12.5, color: GREY, lineSpacingMultiple: 1.1,
    });
    y += 1.02;
  });
  s.addNotes(
    'Frame the problem as accountability, not navigation. Plenty of products tell one person where ' +
    'they are; almost nothing tells a leader that all eight of their group are still on the route.',
  );
}

// ---- 3. related work -----------------------------------------------------

{
  const s = lightSlide('What exists today, and what it leaves out', 'Parameter 1 · Related work');
  const rows = [
    ['Approach', 'What it does well', 'What it does not do'],
    ['Phone apps (Strava, AllTrails, Google Maps)', 'Excellent routing and offline maps for one person', 'Needs coverage to share anything; no group view'],
    ['Satellite messengers (Garmin inReach, SPOT)', 'Works anywhere; SOS to a rescue centre', 'Per-device cost and subscription; one person per unit, no group picture'],
    ['Mesh radios (goTenna, Meshtastic)', 'Off-grid text and position over LoRa', 'A general messaging mesh: no corridor, roster, headcount or duty of care'],
    ['Avalanche beacons / RECCO', 'Finds a buried person fast', 'Only works after the search has started, and needs rescuers with matching gear'],
    ['Walkie-talkies', 'Cheap, instant voice', 'Line of sight, manual, nothing recorded, silence is ambiguous'],
  ];
  const colW = [3.6, 4.3, 4.2];
  table(s, { x: 0.6, y: 1.55, w: 12.1, rows, colW, rowH: 0.62, fontSize: 12.5 });

  card(s, { x: 0.6, y: 5.5, w: 12.1, h: 1.0, fill: 'E8F2EF' });
  s.addText(
    [
      { text: 'The gap:  ', options: { bold: true, color: SEA, breakLine: false } },
      {
        text: 'existing kit tracks an individual or carries messages. None of it answers the ' +
          'leader’s actual question — is my whole group still on the route, and if not, who is not, ' +
          'where were they last, and how long ago?',
        options: { color: INK },
      },
    ],
    {
      x: 0.85, y: 5.62, w: 11.6, h: 0.8, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 13.5, lineSpacingMultiple: 1.15,
    },
  );
  s.addNotes('Be ready for "why not Meshtastic?": it is a messaging mesh, not a safety protocol. ' +
    'No corridor logic, no roster, no headcount, no evidence trail, no duty of care.');
}

// ---- 4. complexity -------------------------------------------------------

{
  const s = lightSlide('Why this is hard', 'Parameter 1 · Complexity');
  const boxes = [
    ['Half-duplex, shared air', 'Every node hears every other. Without back-off and de-duplication, one alert can start a broadcast storm that drowns the channel it needs.'],
    ['Alerts must outrank routine traffic', 'A position report can wait a poll. An SOS cannot. The queue has to be aware of what matters.'],
    ['No return path guarantee', 'A node may be reachable only through a neighbour. Distribution has to survive with no per-hop acknowledgement.'],
    ['Energy versus latency', 'Faster polling means a better picture and a shorter battery life. The trade-off is set by the leader, at run time.'],
    ['Imperfect position data', 'GPS drifts under canopy. A naive threshold flaps the alarm on and off; hysteresis and a fix-quality gate are needed.'],
    ['Small, strict payloads', 'A 32-byte payload budget rules out text protocols. Every field is packed, and the same layout is written twice — firmware and app.'],
  ];
  let x = 0.6, y = 1.6;
  boxes.forEach((bx, i) => {
    const w = 3.83, h = 1.9;
    card(s, { x, y, w, h });
    s.addText(bx[0], {
      x: x + 0.25, y: y + 0.22, w: w - 0.5, h: 0.5, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 14.5, bold: true, color: TEAL,
    });
    s.addText(bx[1], {
      x: x + 0.25, y: y + 0.72, w: w - 0.5, h: 1.0, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 12, color: GREY, lineSpacingMultiple: 1.12,
    });
    x += w + 0.3;
    if (i % 3 === 2) { x = 0.6; y += h + 0.3; }
  });
  s.addNotes('These six constraints are what turn "send a position over radio" into a protocol design problem.');
}

// ---- 5. literature review ------------------------------------------------

{
  const s = lightSlide('Literature review', 'Parameter 2 · Literature review');
  const themes = [
    ['LoRa physical layer and airtime', 'Spreading factor, bandwidth and coding rate set both range and time on air. Airtime drives duty cycle and battery life, so payload size is a design constraint, not an afterthought.', 'Semtech LoRa modulation application notes; LoRa Alliance regional parameters (IN865)'],
    ['Flooding versus routing in sparse nets', 'For a handful of nodes that move continuously, maintained routes cost more than they save. Controlled flooding with TTL and de-duplication is the standard answer.', 'Classic MANET flooding / broadcast-storm literature; Meshtastic design documentation'],
    ['RSSI-based ranging and its error', 'Received signal strength gives a coarse distance with heavy environmental error, usable for zone-level localisation rather than metre-level fixes.', 'RSSI path-loss and fingerprinting localisation literature'],
    ['Geofencing and hysteresis', 'Threshold crossing with a single boundary produces alarm flapping; a two-threshold band is the accepted fix.', 'Standard control-systems hysteresis practice; geofence design guidance'],
  ];
  let y = 1.55;
  themes.forEach((t) => {
    s.addText(t[0], {
      x: 0.6, y, w: 5.0, h: 0.6, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 14, bold: true, color: TEAL, lineSpacingMultiple: 1.05,
    });
    s.addText(t[1], {
      x: 5.7, y, w: 4.3, h: 1.1, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 11.5, color: INK, lineSpacingMultiple: 1.1,
    });
    s.addText(t[2], {
      x: 10.1, y, w: 2.6, h: 1.1, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 10.5, italic: true, color: GREY, lineSpacingMultiple: 1.1,
    });
    y += 1.28;
  });
  s.addText('[Replace the right-hand column with your final citation list before submission.]', {
    x: 0.6, y: 6.75, w: 11.5, h: 0.3, isTextBox: true, margin: 0,
    fontFace: B, fontSize: 10.5, italic: true, color: GOLD,
  });
  s.addNotes('Four themes, each one a decision in the design: airtime budget, flooding over routing, ' +
    'why RSSI is only good enough for zones, and why the corridor needs two thresholds.');
}

// ---- 6. objectives -------------------------------------------------------

{
  const s = lightSlide('Objectives', 'Parameter 5 · Objectives of the project');
  const objs = [
    ['Locate the whole group, offline', 'Every member’s position reaches the leader over the group’s own radio mesh, with no cellular, satellite or fixed infrastructure.'],
    ['Warn before someone is lost', 'Raise an alert when a member leaves a corridor around the planned route, at the moment it happens rather than at the next rest stop.'],
    ['Carry an emergency in one press', 'A single button raises an alert that is repeated until the leader’s unit confirms it, and is relayed by other members if needed.'],
    ['Close the loop with the hiker', 'Tell the person who pressed the button that a human has read it — not merely that a radio received it.'],
    ['Treat silence as a symptom', 'Nothing heard for several polls raises an alert of its own, because that is what a fall looks like from the leader’s side.'],
    ['Leave a record', 'Write the whole trek to an SD card so the group can be accounted for afterwards, and a summary can be read on the phone.'],
  ];
  let y = 1.55;
  objs.forEach((o, i) => {
    disc(s, { x: 0.6, y: y + 0.02, text: String(i + 1), fill: i < 3 ? GOLD : SEA });
    s.addText(o[0], {
      x: 1.22, y: y - 0.02, w: 4.0, h: 0.32, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 14.5, bold: true, color: TEAL,
    });
    s.addText(o[1], {
      x: 5.3, y: y - 0.02, w: 7.3, h: 0.7, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 12.5, color: GREY, lineSpacingMultiple: 1.1,
    });
    y += 0.88;
  });
  s.addNotes('Objectives are written as outcomes for a leader on a hill, not as features.');
}

// ---- 7. proposed solution ------------------------------------------------

{
  const s = lightSlide('The proposed solution', 'Parameter 2 · Proposed solution');
  const tiers = [
    ['Trail Node', 'Carried by each member', ['Own position from GPS', 'Judges itself against the route', 'One-button SOS, with light and buzzer', 'Relays for members it can hear']],
    ['Guide Node', 'Carried by the leader', ['Polls the group on a set interval', 'Holds the roster and the headcount', 'Screen for the whole group at a glance', 'Writes every trek to SD']],
    ['Leader’s phone', 'Paired over Bluetooth', ['Plans the trek and picks the route', 'Live map, alerts and headcount', 'Answers an SOS: help is on the way', 'Post-trek summary, per member']],
  ];
  let x = 0.6;
  tiers.forEach((t, i) => {
    const w = 3.83, h = 4.3;
    card(s, { x, y: 1.6, w, h, fill: i === 1 ? 'E8F2EF' : MIST });
    s.addText(t[0], {
      x: x + 0.28, y: 1.85, w: w - 0.56, h: 0.4, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 20, bold: true, color: TEAL,
    });
    s.addText(t[1], {
      x: x + 0.28, y: 2.28, w: w - 0.56, h: 0.3, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 12, italic: true, color: GOLD,
    });
    s.addText(
      t[2].map((li, k) => ({ text: li, options: { bullet: true, breakLine: k !== t[2].length - 1 } })),
      {
        x: x + 0.28, y: 2.75, w: w - 0.56, h: 2.9, isTextBox: true, margin: 0,
        fontFace: B, fontSize: 12.5, color: INK, lineSpacingMultiple: 1.12, paraSpaceAfter: 7,
      },
    );
    x += w + 0.3;
  });
  s.addText(
    'The phone is a convenience, not a dependency: the Guide Node keeps polling, alerting and ' +
    'logging on its own if the phone is lost, broken or out of battery.',
    {
      x: 0.6, y: 6.15, w: 12.1, h: 0.5, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 13, italic: true, color: GREY,
    },
  );
  s.addNotes('Three tiers. Emphasise the last line: a safety system that dies with a phone battery is not a safety system.');
}

// ---- 8. system architecture ---------------------------------------------

{
  const s = lightSlide('System architecture', 'Parameter 6 · System architecture');
  // The generated diagram, sized to its own 16:9.4 aspect so nothing stretches.
  s.addImage({
    path: path.resolve(__dirname, 'assets', 'architecture.png'),
    x: 0.6, y: 1.68, w: 8.3, h: 4.64,
  });

  const layers = [
    ['Sensing', 'GPS fix on every node, gated on satellite count and HDOP before it is trusted.'],
    ['Mesh transport', 'Framed messages, TTL-limited flooding, de-duplication by source and sequence, priority queue, jittered transmit.'],
    ['Session', 'Poll and status exchange, acknowledgements, SOS with retry, route distribution, trek lifecycle.'],
    ['Presentation', 'The Guide’s screen, and the phone over Bluetooth: roster, map, alerts, logs.'],
  ];
  let y = 1.55;
  layers.forEach((l) => {
    card(s, { x: 9.1, y, w: 3.6, h: 1.12 });
    s.addText(l[0], {
      x: 9.32, y: y + 0.12, w: 3.2, h: 0.28, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 13.5, bold: true, color: SEA,
    });
    s.addText(l[1], {
      x: 9.32, y: y + 0.4, w: 3.2, h: 0.66, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 10.5, color: GREY, lineSpacingMultiple: 1.08,
    });
    y += 1.26;
  });
  s.addNotes('Walk the diagram left to right: members on the trail, the mesh in the middle, the leader and phone on the right, ' +
    'and the crossed-out tower to make the point that none of this needs a network.');
}

// ---- 9. protocol ---------------------------------------------------------

{
  const s = lightSlide('How the mesh actually works', 'Parameter 2 · Technical approach');
  const rows = [
    ['Mechanism', 'What it solves'],
    ['Fixed 7-byte header, payload capped at 32 bytes', 'Keeps time on air short, which is what battery life and duty-cycle limits are made of'],
    ['TTL-limited flooding, no maintained routes', 'Members move constantly; a route would be stale before it was useful'],
    ['De-duplication cache keyed on sender and sequence', 'Stops one relayed alert from becoming a broadcast storm'],
    ['Priority queue with jittered transmit', 'An SOS goes out ahead of routine position reports, and nodes do not all answer at once'],
    ['Poll carries "next poll in N seconds"', 'Lets a node sleep between polls instead of holding its receiver open'],
    ['SOS repeats with a fresh sequence until acknowledged', 'A reused number would be suppressed as a duplicate by every relay on the way'],
    ['Corridor check with two thresholds (100 m out, 80 m back)', 'GPS noise at the boundary cannot flap the alarm on and off'],
    ['Route pushed as CRC-identified chunks, repeated until confirmed', 'Every node judges "off route" against provably the same route'],
  ];
  table(s, { x: 0.6, y: 1.55, w: 12.1, rows, colW: [5.6, 6.5], rowH: 0.56, fontSize: 12.5 });
  s.addNotes('This slide is the heart of the technical approach. Each row is a decision with a reason, ' +
    'not a feature. Expect questions on flooding versus routing, and on the two corridor thresholds.');
}

// ---- 10. route pipeline --------------------------------------------------

{
  const s = lightSlide('Getting a real route onto a 32-byte radio', 'Parameter 2 · Technical approach');
  const steps = [
    ['GPX route', 'A recorded or downloaded track, typically thousands of points'],
    ['Simplify', 'Douglas–Peucker to a 5 m tolerance, tightened until it fits the node’s limit'],
    ['Quantise', 'Whole metres east and north of the first point: 4 bytes a point'],
    ['Identify', 'CRC-32 over the packed bytes becomes the route’s id'],
    ['Distribute', 'Sent in chunks, repeated until every node reports that id'],
  ];
  let x = 0.6;
  steps.forEach((st, i) => {
    const w = 2.28;
    card(s, { x, y: 1.6, w, h: 2.0, fill: i === 4 ? 'E8F2EF' : MIST });
    disc(s, { x: x + 0.22, y: 1.82, text: String(i + 1) });
    s.addText(st[0], {
      x: x + 0.22, y: 2.34, w: w - 0.44, h: 0.3, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 13.5, bold: true, color: TEAL,
    });
    s.addText(st[1], {
      x: x + 0.22, y: 2.66, w: w - 0.44, h: 0.85, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 11, color: GREY, lineSpacingMultiple: 1.1,
    });
    if (i < steps.length - 1) {
      s.addShape(pres.ShapeType.rightArrow, {
        x: x + w + 0.03, y: 2.45, w: 0.24, h: 0.2,
        fill: { color: GOLD }, line: { type: 'none' },
      });
    }
    x += w + 0.3;
  });

  const stats = [
    ['2,401 → 163', 'points after simplification, on a test recording'],
    ['5.46 m', 'worst deviation from the original line'],
    ['28', 'radio frames to send the whole route'],
    ['0.71 m', 'worst error added by whole-metre rounding'],
  ];
  let sx = 0.6;
  stats.forEach((st) => {
    card(s, { x: sx, y: 3.95, w: 2.93, h: 1.5, fill: MIST });
    s.addText(st[0], {
      x: sx + 0.2, y: 4.12, w: 2.53, h: 0.6, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 26, bold: true, color: SEA,
    });
    s.addText(st[1], {
      x: sx + 0.2, y: 4.74, w: 2.53, h: 0.6, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 11, color: GREY, lineSpacingMultiple: 1.1,
    });
    sx += 3.13;
  });
  s.addText(
    'The route’s CRC id is the check that matters: a node that reports a different id is judged to ' +
    'be measuring itself against a different path, and the leader is told so before the trek starts.',
    {
      x: 0.6, y: 5.65, w: 12.1, h: 0.6, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 13, italic: true, color: GREY, lineSpacingMultiple: 1.15,
    },
  );
  s.addNotes('Concrete numbers here are from the project’s own test suite, not estimates.');
}

// ---- 11. the leader's app ------------------------------------------------

{
  const s = lightSlide('The leader’s app', 'Parameter 2 · Proposed solution');
  const feats = [
    ['Set up', 'Pick the route, check in each member by name, set the pace and poll interval, then start the trek. Setup locks while a trek runs, so nothing can be changed underfoot.'],
    ['Live', 'Map with the route, the corridor drawn to scale and every member on it. Headcount, group spread, and how far behind the leader each member is.'],
    ['Alerts', 'An SOS vibrates and sounds until it is answered, and the map takes itself to whoever is in trouble. One tap tells that member help is on the way.'],
    ['Afterwards', 'Each trek is its own file on the card. The phone works out time off route, silences, SOS incidents, distance and battery, per member.'],
  ];
  let y = 1.6;
  feats.forEach((f, i) => {
    card(s, { x: 0.6, y, w: 6.3, h: 1.14 });
    s.addText(f[0], {
      x: 0.85, y: y + 0.14, w: 5.8, h: 0.28, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 14, bold: true, color: TEAL,
    });
    s.addText(f[1], {
      x: 0.85, y: y + 0.42, w: 5.8, h: 0.62, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 11.5, color: GREY, lineSpacingMultiple: 1.1,
    });
    y += 1.26;
  });

  s.addShape(pres.ShapeType.roundRect, {
    x: 7.2, y: 1.6, w: 5.5, h: 4.8, rectRadius: 0.06,
    fill: { color: MIST }, line: { color: 'C9D6DB', width: 1, dashType: 'dash' },
  });
  s.addText('[APP SCREENSHOTS — setup, live map, trek summary]', {
    x: 7.5, y: 3.8, w: 4.9, h: 0.6, isTextBox: true, margin: 0, align: 'center',
    fontFace: B, fontSize: 13, bold: true, color: GREY,
  });
  s.addNotes('Take three screenshots from the phone and drop them into the box on the right.');
}

// ---- 12. methodology -----------------------------------------------------

{
  const s = lightSlide('Methodology', 'Parameter 7 · Methodology');
  const phases = [
    ['1', 'Logic before hardware', 'Frame encoding, de-duplication, the priority queue, corridor hysteresis and the fix-quality gate were written as plain C++ and unit-tested on a PC, where a failure takes a second to find rather than a reflash.'],
    ['2', 'One protocol, written twice, pinned by tests', 'The same packet layouts exist in firmware and in the app. Both test suites assert the same route identifiers, so a one-byte disagreement between the two fails a build instead of a demo.'],
    ['3', 'A simulator that speaks the real bytes', 'A simulated Guide and its nodes run inside the app and exchange exactly the bytes the hardware does, so screens and alerts can be developed and tested with no radios on the desk.'],
    ['4', 'Hardware bring-up, one subsystem at a time', 'Display, storage, GPS and radio were each brought up in isolation with their own test sketch before being combined.'],
    ['5', 'Field validation', 'Range, loss and battery measured outdoors on the real route, against the figures the design assumed.'],
  ];
  let y = 1.55;
  phases.forEach((p, i) => {
    disc(s, { x: 0.6, y: y + 0.06, text: p[0], fill: i < 4 ? SEA : GOLD });
    s.addText(p[1], {
      x: 1.22, y, w: 3.5, h: 0.6, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 14, bold: true, color: TEAL, lineSpacingMultiple: 1.05,
    });
    s.addText(p[2], {
      x: 4.9, y, w: 7.8, h: 0.9, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 12, color: GREY, lineSpacingMultiple: 1.12,
    });
    y += 1.05;
  });
  s.addText(
    'Verification so far: 93 automated tests on the application and protocol, plus native unit tests ' +
    'for the shared logic — several of them written to reproduce a fault found on hardware, so it cannot return.',
    {
      x: 0.6, y: 6.5, w: 12.1, h: 0.5, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 12.5, italic: true, color: SEA,
    },
  );
  s.addNotes('If asked "how do you know it works": automated tests, a simulator that speaks real bytes, ' +
    'and subsystem bring-up sketches. Phase 5 is what remains.');
}

// ---- 13. feasibility -----------------------------------------------------

{
  const s = lightSlide('Feasibility', 'Parameter 2 · Feasibility');
  const cols = [
    ['Technical', [
      'Both firmware images build and run within the modules’ flash and memory, with headroom left for the next phase',
      'Radio and Bluetooth run together on the leader’s unit, so the phone stays connected for the whole trek',
      'Payloads stay within one radio frame, keeping time on air — and therefore duty cycle — low',
    ]],
    ['Operational', [
      'Nothing to install on the hill, and nothing to subscribe to',
      'Poll interval is the leader’s dial: faster picture, or longer battery',
      'Works with routes the group already has, as ordinary GPX files',
    ]],
    ['Economic', [
      'Built from commodity modules available in India',
      'One-time cost per member, against a recurring cost per device for satellite alternatives',
      'Open-source toolchain throughout: no licence cost',
    ]],
  ];
  let x = 0.6;
  cols.forEach((c, i) => {
    const w = 3.83;
    card(s, { x, y: 1.6, w, h: 4.1, fill: i === 0 ? 'E8F2EF' : MIST });
    s.addText(c[0], {
      x: x + 0.28, y: 1.85, w: w - 0.56, h: 0.4, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 19, bold: true, color: TEAL,
    });
    s.addText(
      c[1].map((li, k) => ({ text: li, options: { bullet: true, breakLine: k !== c[1].length - 1 } })),
      {
        x: x + 0.28, y: 2.35, w: w - 0.56, h: 3.1, isTextBox: true, margin: 0,
        fontFace: B, fontSize: 12, color: INK, lineSpacingMultiple: 1.12, paraSpaceAfter: 8,
      },
    );
    x += w + 0.3;
  });
  s.addText(
    'Still to be measured on hardware: range and packet loss along a real route, and battery life over a full day.',
    {
      x: 0.6, y: 5.95, w: 12.1, h: 0.4, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 12.5, italic: true, color: GOLD,
    },
  );
  s.addNotes('Say plainly what is measured and what is not. Examiners trust a project that knows the difference.');
}

// ---- 14. cost and resources ---------------------------------------------

{
  const s = lightSlide('Cost and resources', 'Parameter 3 · Cost and resources');
  const rows = [
    ['Item', 'Where it goes', 'Qty', 'Indicative ₹'],
    ['ESP32 development board', 'Trail Node controller', '3', '[  ]'],
    ['ESP32-S3 board with microSD', 'Guide Node controller', '1', '[  ]'],
    ['LoRa module (868/865 MHz)', 'Every node', '4', '[  ]'],
    ['Antenna: pigtail + whip', 'Every node', '4', '106 each'],
    ['GPS module', 'Every node', '4', '[  ]'],
    ['Colour display', 'Guide Node', '1', '[  ]'],
    ['microSD card', 'Guide Node', '1', '[  ]'],
    ['Battery, charger module, button, buzzer, enclosure', 'Every node', '—', '[  ]'],
  ];
  table(s, { x: 0.6, y: 1.55, w: 7.9, rows, colW: [3.5, 2.4, 0.7, 1.3], rowH: 0.44, fontSize: 12 });

  card(s, { x: 8.8, y: 1.55, w: 3.9, h: 2.2, fill: 'E8F2EF' });
  s.addText('Cost model', {
    x: 9.05, y: 1.75, w: 3.4, h: 0.3, isTextBox: true, margin: 0,
    fontFace: B, fontSize: 14, bold: true, color: TEAL,
  });
  s.addText(
    'One-time cost per member, shared across every trek the group runs. Satellite messengers charge ' +
    'per device and then per month, for one person each.',
    {
      x: 9.05, y: 2.1, w: 3.4, h: 1.5, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 12, color: GREY, lineSpacingMultiple: 1.15,
    },
  );

  card(s, { x: 8.8, y: 3.95, w: 3.9, h: 2.5 });
  s.addText('Software and tooling: ₹0', {
    x: 9.05, y: 4.15, w: 3.4, h: 0.3, isTextBox: true, margin: 0,
    fontFace: B, fontSize: 14, bold: true, color: SEA,
  });
  s.addText(
    [
      { text: 'Arduino toolchain, open-source radio and Bluetooth libraries', options: { bullet: true, breakLine: true } },
      { text: 'Flutter for the Android application', options: { bullet: true, breakLine: true } },
      { text: 'Routes from OpenStreetMap, credited in the app', options: { bullet: true, breakLine: true } },
      { text: 'No cloud service, no server, no subscription', options: { bullet: true } },
    ],
    {
      x: 9.05, y: 4.5, w: 3.4, h: 1.8, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 11.5, color: INK, lineSpacingMultiple: 1.1, paraSpaceAfter: 6,
    },
  );
  s.addText('[Fill the ₹ column with your actual purchase prices before submission.]', {
    x: 0.6, y: 6.65, w: 7.9, h: 0.3, isTextBox: true, margin: 0,
    fontFace: B, fontSize: 10.5, italic: true, color: GOLD,
  });
  s.addNotes('Leave the rupee column blank rather than guessing: an examiner may ask where a number came from.');
}

// ---- 15. environment and sustainability ---------------------------------

{
  const s = lightSlide('Environmental relevance and sustainability', 'Parameter 3 · Environment and sustainability');
  const items = [
    ['No infrastructure on the hill', 'Nothing is installed, powered or maintained in the landscape. The system arrives and leaves with the group, which matters in protected and forested areas.'],
    ['Low power by design', 'Short payloads, a poll interval the leader controls, and a wake hint that lets a node sleep between polls rather than listening continuously.'],
    ['Rechargeable and repairable', 'Commodity cells and separate modules: a failed radio or GPS is replaced on its own instead of discarding a sealed unit.'],
    ['Long service life', 'Nothing depends on a vendor’s cloud staying online, so the hardware does not become useless when a service is withdrawn.'],
    ['Reused, not generated, map data', 'Routes come from open data the group already has; nothing is surveyed or built on the ground.'],
    ['Safety is an environmental good', 'A group that is accounted for is a group that does not need a search party — which is the most disruptive thing that can happen to a hillside.'],
  ];
  let x = 0.6, y = 1.6;
  items.forEach((it, i) => {
    const w = 3.83, h = 2.3;
    card(s, { x, y, w, h, fill: i % 2 === 0 ? MIST : 'E8F2EF' });
    s.addText(it[0], {
      x: x + 0.25, y: y + 0.24, w: w - 0.5, h: 0.6, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 14, bold: true, color: TEAL, lineSpacingMultiple: 1.05,
    });
    s.addText(it[1], {
      x: x + 0.25, y: y + 0.85, w: w - 0.5, h: 1.3, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 11.5, color: GREY, lineSpacingMultiple: 1.12,
    });
    x += w + 0.3;
    if (i % 3 === 2) { x = 0.6; y += h + 0.25; }
  });
  s.addNotes('Do not oversell this. The honest environmental argument is "nothing installed, nothing subscribed, nothing wasted".');
}

// ---- 16. team ------------------------------------------------------------

{
  const s = lightSlide('Group formation and responsibilities', 'Parameter 4 · Group and individual responsibilities');
  const rows = [
    ['Member', 'Owns', 'Deliverables so far'],
    ['[NAME 1]', '[AREA — e.g. mesh protocol and node firmware]', '[e.g. frame format, de-duplication, priority queue, SOS retry]'],
    ['[NAME 2]', '[AREA — e.g. Guide unit: display, storage, Bluetooth]', '[e.g. roster and headcount, per-trek logging, screens]'],
    ['[NAME 3]', '[AREA — e.g. Android application]', '[e.g. live map, alerts, route import, trek summary]'],
    ['[NAME 4]', '[AREA — e.g. hardware, power and field testing]', '[e.g. wiring, enclosures, battery measurement, range trials]'],
  ];
  table(s, { x: 0.6, y: 1.55, w: 12.1, rows, colW: [2.4, 4.7, 5.0], rowH: 0.72, fontSize: 12.5 });

  card(s, { x: 0.6, y: 5.35, w: 12.1, h: 1.2, fill: 'E8F2EF' });
  s.addText('Shared across the group', {
    x: 0.85, y: 5.5, w: 11.6, h: 0.3, isTextBox: true, margin: 0,
    fontFace: B, fontSize: 13.5, bold: true, color: TEAL,
  });
  s.addText(
    'The packet layouts are a contract every member codes against, so they are reviewed together and ' +
    'pinned by tests on both sides. Integration testing, the demonstration and the report are joint work.',
    {
      x: 0.85, y: 5.83, w: 11.6, h: 0.6, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 12.5, color: GREY, lineSpacingMultiple: 1.15,
    },
  );
  s.addText('[Replace the names and areas with your actual split.]', {
    x: 0.6, y: 6.7, w: 11.5, h: 0.3, isTextBox: true, margin: 0,
    fontFace: B, fontSize: 10.5, italic: true, color: GOLD,
  });
  s.addNotes('Be specific about who wrote what — this parameter is marked on evidence, not on claims.');
}

// ---- 17. tools -----------------------------------------------------------

{
  const s = lightSlide('Domain, technology and tools', 'Parameter 8 · Domain, technology and tools');
  const groups = [
    ['Domain', ['Low-power wide-area radio (LoRa) and sub-GHz regional rules', 'Mesh networking: flooding, de-duplication, time-to-live', 'Satellite positioning and fix quality', 'Geodesy: projection, distance to a path, route simplification']],
    ['Embedded', ['ESP32 and ESP32-S3, FreeRTOS tasks and queues', 'C++ firmware on the Arduino core', 'SPI radio driver, Bluetooth Low Energy server, SD/FAT storage', 'Non-volatile storage for routes and settings']],
    ['Application', ['Flutter and Dart, Android', 'Bluetooth Low Energy client, binary packet decoding', 'Custom map rendering and GPX import', 'On-device analysis of the trek log']],
    ['Practice', ['Git, with the protocol documented alongside the code', 'Automated tests on both sides of the wire', 'Native unit tests for shared logic', 'Command-line builds for firmware and application']],
  ];
  let x = 0.6;
  groups.forEach((g, i) => {
    const w = 2.98;
    card(s, { x, y: 1.6, w, h: 4.6, fill: i % 2 === 0 ? MIST : 'E8F2EF' });
    s.addText(g[0], {
      x: x + 0.22, y: 1.82, w: w - 0.44, h: 0.35, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 18, bold: true, color: TEAL,
    });
    s.addText(
      g[1].map((li, k) => ({ text: li, options: { bullet: true, breakLine: k !== g[1].length - 1 } })),
      {
        x: x + 0.22, y: 2.25, w: w - 0.44, h: 3.7, isTextBox: true, margin: 0,
        fontFace: B, fontSize: 11.5, color: INK, lineSpacingMultiple: 1.12, paraSpaceAfter: 7,
      },
    );
    x += w + 0.27;
  });
  s.addNotes('Expect a question from this slide: why LoRa and not Bluetooth mesh or Wi-Fi. Answer: range per milliwatt, and sub-GHz penetration through terrain and canopy.');
}

// ---- 18. progress and plan ----------------------------------------------

{
  const s = lightSlide('Where the project stands', 'Progress and plan');
  const done = [
    'Shared protocol logic, unit-tested away from hardware',
    'Node and Guide firmware: polling, status, acknowledgement, SOS with retry',
    'Corridor checking with hysteresis and a fix-quality gate',
    'Route pipeline end to end: import, simplify, identify, distribute, verify',
    'Trek lifecycle: start, pause, end, with a record per trek on the card',
    'Android application: setup, live map, alerts, per-trek summary',
  ];
  const next = [
    'Radio module integration and range trials along a real route',
    'Power measurement over a full day, and sleep between polls',
    'Enclosures and field-worthy wiring for each node',
    'Layer 2: locating a member whose node has no GPS, from signal strength alone',
  ];
  card(s, { x: 0.6, y: 1.6, w: 6.05, h: 4.5, fill: 'E8F2EF' });
  s.addText('Built and tested', {
    x: 0.85, y: 1.8, w: 5.55, h: 0.35, isTextBox: true, margin: 0,
    fontFace: H, fontSize: 19, bold: true, color: SEA,
  });
  s.addText(
    done.map((li, k) => ({ text: li, options: { bullet: true, breakLine: k !== done.length - 1 } })),
    {
      x: 0.85, y: 2.25, w: 5.55, h: 3.6, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 12.5, color: INK, lineSpacingMultiple: 1.12, paraSpaceAfter: 9,
    },
  );

  card(s, { x: 6.95, y: 1.6, w: 5.75, h: 4.5 });
  s.addText('Next', {
    x: 7.2, y: 1.8, w: 5.25, h: 0.35, isTextBox: true, margin: 0,
    fontFace: H, fontSize: 19, bold: true, color: GOLD,
  });
  s.addText(
    next.map((li, k) => ({ text: li, options: { bullet: true, breakLine: k !== next.length - 1 } })),
    {
      x: 7.2, y: 2.25, w: 5.25, h: 3.0, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 12.5, color: INK, lineSpacingMultiple: 1.12, paraSpaceAfter: 9,
    },
  );
  s.addText(
    'Layer 2 is the novel contribution: a member carrying a beacon with no satellite receiver — a child, ' +
    'or a node whose GPS has failed — located from signal strength measured by the nodes that can hear it.',
    {
      x: 7.2, y: 4.9, w: 5.25, h: 1.0, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 11.5, italic: true, color: GREY, lineSpacingMultiple: 1.15,
    },
  );
  s.addNotes('Keep Layer 2 at this level of detail only — it is the part worth protecting.');
}

// ---- 19. close -----------------------------------------------------------

{
  const s = darkSlide();
  s.addImage({ path: LOGO, x: 5.0, y: 0.55, w: 3.3, h: 3.3 });
  s.addText('DishaDoot', {
    x: 0.6, y: 3.95, w: 12.1, h: 0.8, isTextBox: true, margin: 0, align: 'center',
    fontFace: H, fontSize: 40, bold: true, color: PAPER,
  });
  s.addText('Every member accounted for, with no network at all.', {
    x: 0.6, y: 4.75, w: 12.1, h: 0.45, isTextBox: true, margin: 0, align: 'center',
    fontFace: B, fontSize: 17, color: GOLD,
  });
  s.addText('Thank you  ·  Questions', {
    x: 0.6, y: 5.5, w: 12.1, h: 0.4, isTextBox: true, margin: 0, align: 'center',
    fontFace: B, fontSize: 14, color: 'C9D6DB',
  });
  s.addNotes('Close on the one-line claim, then take questions.');
}

pres.writeFile({ fileName: path.resolve(__dirname, process.argv[2] || 'DishaDoot-MidSem.pptx') })
  .then((f) => console.log('wrote', f));
