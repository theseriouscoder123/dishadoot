#pragma once
#include <stdint.h>

#include "lora_airtime.h"

// Channel plans and modulation presets, kept as data so the radio driver and
// the planning documents cannot drift apart.
//
// NOTHING HERE IS A COMMITMENT TO A RADIO. The band is still open: the project
// owns four Ebyte E220 (IN865) modules nobody can solder, and is leaning
// towards an Ai-Thinker Ra-06 without that being final. Both plans are written
// down so the arithmetic can be run for either before the money is spent.

namespace mesh {

// ---------------------------------------------------------------- IN865
// LoRa Alliance regional parameters for India, 865-867 MHz. Three mandatory
// join channels; the Alliance plan carries no duty-cycle limit, unlike EU868.
constexpr uint32_t IN865_CHANNELS_HZ[] = {
    865062500,
    865402500,
    865985000,
};
constexpr uint8_t IN865_CHANNEL_COUNT = 3;
constexpr uint16_t IN865_DUTY_PERMILLE = 1000; // no limit; see AirtimeBudget

// ---------------------------------------------------------------- 433 MHz
// India delicenses 433.0-434.8 MHz, but narrowband: the commonly cited figures
// are ~10 kHz channel bandwidth and ~10 mW ERP, which this project's notes
// record as NOT verified against the GSR 698(E) text.
//
// The consequence is the important part, and it is a design constraint rather
// than a footnote: **125 kHz LoRa does not fit inside a 10 kHz channel.** If
// the Ra-06 is chosen on the grounds that it is easier to solder, the legal
// channel is narrower than the modulation this project's timing assumes, and
// either the bandwidth drops (making every number in lora_airtime far worse)
// or the deployment is not compliant. Settle this before ordering.
constexpr uint32_t IN433_BAND_LOW_HZ = 433000000;
constexpr uint32_t IN433_BAND_HIGH_HZ = 434800000;
constexpr uint32_t IN433_MAX_BANDWIDTH_HZ = 10000; // unverified
constexpr uint16_t IN433_DUTY_PERMILLE = 100;      // 10%, unverified

// ---------------------------------------------------------------- presets
// Named rather than numbered, because the trade is range against how often the
// group can be polled, and that is a decision someone should make on purpose.

// Fastest. Shortest range. One poll round for 7 nodes costs about half a
// second, so a 5 s poll interval is comfortable.
constexpr LoraConfig LORA_FAST{7, 125000, CodingRate::CR4_5, 8, true, true};

// The middle. Roughly 1.8 s per round for 7 nodes.
constexpr LoraConfig LORA_BALANCED{9, 125000, CodingRate::CR4_5, 8, true, true};

// Long range. Over 3 s per round for 7 nodes -- the poll interval has to grow
// to match, and this is the setting that forces the protocol rework.
constexpr LoraConfig LORA_LONG{10, 125000, CodingRate::CR4_5, 8, true, true};

// Maximum range, and almost unusable for a polled roster: a single roster
// frame is over five seconds of airtime. Kept so the numbers can be shown.
constexpr LoraConfig LORA_EXTREME{12, 125000, CodingRate::CR4_5, 8, true, true};

} // namespace mesh
