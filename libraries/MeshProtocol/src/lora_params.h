#pragma once
#include <stdint.h>

#include "lora_airtime.h"

// Channel plans and modulation presets, kept as data so the radio driver and
// the planning documents cannot drift apart.
//
// NOTHING HERE IS A COMMITMENT TO A RADIO. The band is still open: the project
// owns four Ebyte E220 (865-868 MHz) modules and is weighing hand-soldering
// them against buying an easier-to-solder 433 MHz part. Both plans are written
// down so the arithmetic can be run for either before the money is spent.
//
// Sources, checked 2026-10-15 against the Gazette of India rather than blogs:
//   865-868 MHz : G.S.R. 853(E), 10 Dec 2021 -- "Use of Low Power Equipment in
//                 the Frequency Band 865-868 MHz for Short Range Devices
//                 (Exemption from Licence) Rules, 2021". Supersedes the 2005
//                 RFID rules, which is why older material says 865-867.
//   433.05-434.79 MHz : G.S.R. 347(E), 9 May 2022. Supersedes GSR 680(E)/2012
//                 and GSR 698(E)/2015.
// Both still require Equipment Type Approval (ETA) from WPC.

namespace mesh {

// ---------------------------------------------------------------- IN865
// The band is 865-868 MHz as of the 2021 rules. These three channels are the
// LoRa Alliance IN865 defaults and sit inside it.
constexpr uint32_t IN865_CHANNELS_HZ[] = {
    865062500,
    865402500,
    865985000,
};
constexpr uint8_t IN865_CHANNEL_COUNT = 3;

// India imposes a duty cycle, whatever the LoRa Alliance regional parameters
// say. G.S.R. 853(E) sorts devices into tables, and which table this project
// falls under is the single most consequential regulatory fact about it:
//
//   Table I  (non-specific SRD): 25 mW e.r.p., 1% duty, and FHSS with a
//            maximum occupied bandwidth of 50 kHz over 58+ hop channels.
//            125 kHz LoRa does NOT fit here.
//
//   Table II (Tracking, Tracing and Data Acquisition): 500 mW e.r.p., channel
//            bandwidth up to 200 kHz, Adaptive Power Control REQUIRED, duty
//            cycle 10% for network access points and 2.5% otherwise.
//            125 kHz LoRa fits comfortably, at twenty times Table I's power.
//
// This project is a Table II device. The Table II note names, verbatim,
// "Emergency detection of buried victims ... such as detecting avalanche
// victims; Person detection and collision avoidance" -- which is this system.
constexpr uint16_t IN865_DUTY_PERMILLE_DEVICE = 25;  // 2.5%, trail nodes
constexpr uint16_t IN865_DUTY_PERMILLE_ACCESS = 100; // 10%, the Guide
constexpr uint32_t IN865_MAX_CHANNEL_BW_HZ = 200000;
constexpr uint16_t IN865_MAX_ERP_MW = 500;

// The rules define duty cycle as cumulative transmit time over an observation
// interval, but do not put a number on that interval -- they point at
// EN 300 220, which uses one hour. AirtimeBudget defaults to the same.
constexpr uint32_t IN865_DUTY_WINDOW_MS = 3600000;

// ---------------------------------------------------------------- 433 MHz
// G.S.R. 347(E) (2022): 10 mW e.r.p., 10% duty cycle, and -- importantly --
// **no occupied-bandwidth restriction**. The widely repeated "10 kHz" cap came
// from the 2015 rules this notification superseded. So 125 kHz LoRa is not
// excluded here on bandwidth grounds.
//
// The real objection to 433 is power, and it is decisive: 10 mW against
// Table II's 500 mW at 865 MHz is 17 dB, which is worth far more range than
// the lower carrier frequency gives back.
constexpr uint32_t IN433_BAND_LOW_HZ = 433050000;
constexpr uint32_t IN433_BAND_HIGH_HZ = 434790000;
constexpr uint16_t IN433_MAX_ERP_MW = 10;
constexpr uint16_t IN433_DUTY_PERMILLE = 100; // 10%

// ---------------------------------------------------------------- presets
// Named rather than numbered, because the trade is range against how often the
// group can be polled, and that is a decision someone should make on purpose.
//
// Note that under a 2.5% duty cycle the *regulator*, not the airtime, sets the
// poll interval at every one of these: a node may send one STATUS every 2.7 s
// at SF7 and every 16.5 s at SF10. See docs/lora-timing.md.

// Fastest. Shortest range. The only preset where a sub-5 s poll interval is
// legal for a trail node.
constexpr LoraConfig LORA_FAST{7, 125000, CodingRate::CR4_5, 8, true, true};

// The middle. One STATUS per node per ~9 s at 2.5%.
constexpr LoraConfig LORA_BALANCED{9, 125000, CodingRate::CR4_5, 8, true, true};

// Long range, and the setting that forces the protocol rework: 16.5 s between
// a node's STATUS frames before anything else is considered.
constexpr LoraConfig LORA_LONG{10, 125000, CodingRate::CR4_5, 8, true, true};

// Maximum range, and unusable for a polled roster: one STATUS per node per
// minute. Kept so the numbers can be shown.
constexpr LoraConfig LORA_EXTREME{12, 125000, CodingRate::CR4_5, 8, true, true};

} // namespace mesh
