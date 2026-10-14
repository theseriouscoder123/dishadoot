#pragma once
#include <cstdint>

namespace mesh {

// Plain data in/out on purpose — decoupled from TinyGPS++ so this is
// unit-testable natively without any GPS hardware or Arduino headers.
// Feed it gps.satellites.value() / gps.hdop.hdop() from TinyGPS++ once wired.
struct GpsFixQuality {
    uint8_t satellites;
    double hdop;
};

class FixQualityGate {
public:
    FixQualityGate(uint8_t minSatellites = 4, double maxHdop = 5.0)
        : minSatellites_(minSatellites), maxHdop_(maxHdop) {}

    bool isTrustworthy(const GpsFixQuality& q) const {
        return q.satellites >= minSatellites_ && q.hdop <= maxHdop_;
    }

private:
    uint8_t minSatellites_;
    double maxHdop_;
};

} // namespace mesh
