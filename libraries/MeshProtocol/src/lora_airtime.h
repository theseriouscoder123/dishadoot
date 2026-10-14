#pragma once
#include <stdint.h>
#include <stddef.h>

#include "frame.h"

// Time-on-air for a LoRa packet, from the Semtech formula used by both the
// SX127x and SX126x families. No radio, no Arduino headers -- this is the
// arithmetic the rest of the system has to be designed around, and it is
// unit-tested natively.
//
// Why this matters more than it looks: ESP-NOW delivers a frame in about a
// millisecond, so the mesh has never had to think about how long it occupies
// the air. LoRa is three orders of magnitude slower. One poll plus seven
// replies at SF10 is over three seconds of airtime, which is a hard floor on
// the poll interval before a single relay hop or retry is considered. Design
// decisions above the radio -- poll cadence, retry windows, whether the roster
// goes out every cycle or only on change -- follow from these numbers.

namespace mesh {

// Denominator of the 4/x coding rate, as the radio drivers express it.
enum class CodingRate : uint8_t {
    CR4_5 = 5,
    CR4_6 = 6,
    CR4_7 = 7,
    CR4_8 = 8,
};

struct LoraConfig {
    uint8_t spreadingFactor = 10;    // 7..12
    uint32_t bandwidthHz = 125000;   // 125k / 250k / 500k
    CodingRate codingRate = CodingRate::CR4_5;
    uint16_t preambleSymbols = 8;
    bool explicitHeader = true;
    bool crcOn = true;

    // The low-data-rate optimisation is mandatory once a symbol lasts longer
    // than 16 ms (SF11 and SF12 at 125 kHz), and it costs airtime, so it is
    // derived rather than left to the caller to remember.
    bool lowDataRateOptimize() const;
};

// One chip-symbol, in microseconds.
uint32_t symbolTimeUs(const LoraConfig& cfg);

// Airtime of a packet carrying `payloadBytes` of PHY payload.
uint32_t timeOnAirUs(const LoraConfig& cfg, uint8_t payloadBytes);

// Airtime of one of this project's mesh frames, header included. `payloadLen`
// is the mesh payload, the same number that goes in the frame header.
uint32_t frameTimeOnAirUs(const LoraConfig& cfg, uint8_t payloadLen);

// Airtime of a full poll round: the Guide's POLL plus one STATUS from each of
// `nodeCount` trail nodes. This is the floor under the poll interval -- the
// air is simply busy for this long, before any relay, retry or roster.
uint32_t pollRoundUs(const LoraConfig& cfg, uint8_t nodeCount,
                     uint8_t pollPayloadLen, uint8_t statusPayloadLen);

// Bits per second of the modulation itself, for sanity checks and for showing
// the leader why a big trail upload takes as long as it does.
uint32_t bitrateBps(const LoraConfig& cfg);

} // namespace mesh
