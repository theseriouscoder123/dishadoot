#include "lora_airtime.h"

#include <math.h>

namespace mesh {

bool LoraConfig::lowDataRateOptimize() const {
    // Mandatory when a symbol is longer than 16 ms. Comparing in microseconds
    // avoids a floating-point equality question right at the SF11/125k edge.
    return symbolTimeUs(*this) > 16000;
}

uint32_t symbolTimeUs(const LoraConfig& cfg) {
    if (cfg.bandwidthHz == 0) return 0;
    const double tsym = (double)(1UL << cfg.spreadingFactor) / (double)cfg.bandwidthHz;
    return (uint32_t)llround(tsym * 1e6);
}

uint32_t timeOnAirUs(const LoraConfig& cfg, uint8_t payloadBytes) {
    if (cfg.bandwidthHz == 0 || cfg.spreadingFactor < 6) return 0;

    const double sf = cfg.spreadingFactor;
    const double tsymUs = (double)(1UL << cfg.spreadingFactor) * 1e6 / (double)cfg.bandwidthHz;
    const double de = cfg.lowDataRateOptimize() ? 1.0 : 0.0;
    const double crc = cfg.crcOn ? 1.0 : 0.0;
    // The implicit-header saving, not a header cost: an explicit header is the
    // baseline and implicit mode subtracts 20 bits.
    const double ih = cfg.explicitHeader ? 0.0 : 1.0;

    const double numerator = 8.0 * payloadBytes - 4.0 * sf + 28.0 + 16.0 * crc - 20.0 * ih;
    const double denominator = 4.0 * (sf - 2.0 * de);

    double payloadSymbols = 8.0;
    if (numerator > 0.0) {
        payloadSymbols += ceil(numerator / denominator) * (double)cfg.codingRate;
    }

    const double preambleUs = ((double)cfg.preambleSymbols + 4.25) * tsymUs;
    return (uint32_t)llround(preambleUs + payloadSymbols * tsymUs);
}

uint32_t frameTimeOnAirUs(const LoraConfig& cfg, uint8_t payloadLen) {
    if (payloadLen > MAX_PAYLOAD_LEN) payloadLen = MAX_PAYLOAD_LEN;
    return timeOnAirUs(cfg, (uint8_t)(HEADER_LEN + payloadLen));
}

uint32_t pollRoundUs(const LoraConfig& cfg, uint8_t nodeCount,
                     uint8_t pollPayloadLen, uint8_t statusPayloadLen) {
    const uint32_t poll = frameTimeOnAirUs(cfg, pollPayloadLen);
    const uint32_t status = frameTimeOnAirUs(cfg, statusPayloadLen);
    return poll + (uint32_t)nodeCount * status;
}

uint32_t bitrateBps(const LoraConfig& cfg) {
    if (cfg.spreadingFactor == 0) return 0;
    // SF * BW / 2^SF, scaled by the coding rate.
    const double raw = (double)cfg.spreadingFactor * (double)cfg.bandwidthHz /
                       (double)(1UL << cfg.spreadingFactor);
    return (uint32_t)llround(raw * 4.0 / (double)cfg.codingRate);
}

} // namespace mesh
