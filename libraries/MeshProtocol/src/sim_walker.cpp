#include "sim_walker.h"
#include <cmath>

namespace mesh {

void SimulatedWalker::begin(const Trail& trail, double startDistanceM, double speedMps, uint32_t nowMs) {
    trail_ = trail;
    trailLengthM_ = trailLengthMeters(trail);
    distanceM_ = startDistanceM;
    if (distanceM_ < 0.0) distanceM_ = 0.0;
    if (trailLengthM_ > 0.0 && distanceM_ > trailLengthM_) distanceM_ = trailLengthM_;
    speedMps_ = speedMps;
    driftM_ = 0.0;
    driftTargetM_ = 0.0;
    direction_ = 1;
    paused_ = false;
    lastMs_ = nowMs;
    recomputePosition();
}

void SimulatedWalker::update(uint32_t nowMs) {
    uint32_t elapsed = nowMs - lastMs_;
    if (elapsed == 0) return;
    lastMs_ = nowMs;

    double dt = elapsed / 1000.0;

    if (!paused_ && trailLengthM_ > 0.0) {
        distanceM_ += direction_ * speedMps_ * dt;
        if (distanceM_ >= trailLengthM_) {
            distanceM_ = trailLengthM_;
            // Ping-pong keeps an unattended demo moving; otherwise the hiker
            // has arrived and stays at the end.
            if (pingPong_) direction_ = -1;
        } else if (distanceM_ <= 0.0) {
            distanceM_ = 0.0;
            direction_ = 1;
        }
    }

    if (driftM_ != driftTargetM_) {
        double step = driftRateMps_ * dt;
        double remaining = driftTargetM_ - driftM_;
        driftM_ += (fabs(remaining) <= step) ? remaining : copysign(step, remaining);
    }

    recomputePosition();
}

void SimulatedWalker::recomputePosition() {
    if (!trail_.points || trail_.count == 0) return;

    double hx = 0.0, hy = 1.0;
    GeoPoint base = pointAlongTrail(trail_, distanceM_, &hx, &hy);

    if (driftM_ == 0.0) {
        position_ = base;
        return;
    }

    // Offset perpendicular to the direction of travel: (-hy, hx) is the left normal.
    position_ = fromLocalMeters(driftM_ * -hy, driftM_ * hx, base);
}

} // namespace mesh
