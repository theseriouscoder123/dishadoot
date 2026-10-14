#pragma once
#include <cstdint>
#include "corridor.h"
#include "gps_gate.h"

namespace mesh {

// Stands in for a GPS receiver so the mesh can be demonstrated indoors, where
// no real fix is possible. Walks a hiker along a trail at a set speed and can
// be pushed sideways off it on command to trigger the corridor check.
class SimulatedWalker {
public:
    void begin(const Trail& trail, double startDistanceM, double speedMps, uint32_t nowMs);

    // Advances along the trail and ramps any pending drift. Safe to call often.
    void update(uint32_t nowMs);

    GeoPoint position() const { return position_; }
    double distanceAlongM() const { return distanceM_; }
    double driftM() const { return driftM_; }
    double speedMps() const { return speedMps_; }
    bool reversing() const { return direction_ < 0; }

    // Lateral offset from the trail, in meters. Ramps in rather than jumping,
    // so the corridor threshold and its hysteresis band are visible as it moves.
    void setDriftTarget(double meters) { driftTargetM_ = meters; }
    void setDriftRate(double metersPerSec) { driftRateMps_ = metersPerSec; }
    double driftTargetM() const { return driftTargetM_; }

    void setSpeed(double metersPerSec) { speedMps_ = metersPerSec; }
    void setPaused(bool paused) { paused_ = paused; }
    bool paused() const { return paused_; }

    // Off: walk to the end of the trail and stop there, as a hiker who has
    // arrived does. On (the default): bounce between the ends forever, which
    // keeps an unattended bench demo moving.
    void setPingPong(bool on) { pingPong_ = on; }
    bool arrived() const { return !pingPong_ && trailLengthM_ > 0.0 && distanceM_ >= trailLengthM_; }

    // Fix quality handed to FixQualityGate. Defaults are a healthy fix;
    // lower the satellite count or raise HDOP to demo the gate rejecting one.
    void setFixQuality(uint8_t satellites, double hdop) { quality_ = {satellites, hdop}; }
    GpsFixQuality fixQuality() const { return quality_; }

private:
    void recomputePosition();

    Trail trail_{nullptr, nullptr, 0};
    GeoPoint position_{0.0, 0.0};
    GpsFixQuality quality_{9, 1.1};

    double trailLengthM_ = 0.0;
    double distanceM_ = 0.0;
    double speedMps_ = 1.4;
    double driftM_ = 0.0;
    double driftTargetM_ = 0.0;
    double driftRateMps_ = 10.0;
    int direction_ = 1;
    bool paused_ = false;
    bool pingPong_ = true;
    uint32_t lastMs_ = 0;
};

} // namespace mesh
