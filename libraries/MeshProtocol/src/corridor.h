#pragma once
#include <cstddef>

namespace mesh {

struct GeoPoint {
    double lat;
    double lon;
};

// Equirectangular projection between lat/lon and local metres around `origin`.
// Fine for trail-scale distances; not for long or near-pole spans.
void toLocalMeters(const GeoPoint& p, const GeoPoint& origin, double& x, double& y);
GeoPoint fromLocalMeters(double x, double y, const GeoPoint& origin);

// Approximate distance in meters from `point` to the nearest point on
// segment [a, b], using an equirectangular projection local to `a`.
double distanceToSegmentMeters(const GeoPoint& point, const GeoPoint& a, const GeoPoint& b);

// An ordered list of waypoints. Points must outlive the Trail.
struct Trail {
    const char* name;
    const GeoPoint* points;
    size_t count;
};

// Shortest distance from `point` to any segment of the trail.
// Returns -1 if the trail has no points.
double distanceToTrackMeters(const GeoPoint& point, const Trail& trail);

// Total trail length along all segments, in meters.
double trailLengthMeters(const Trail& trail);

// Position at `distanceM` along the trail, clamped to the endpoints.
// `headingX`/`headingY` receive the unit direction of travel in local metres
// relative to the returned point; pass nullptr if not needed.
GeoPoint pointAlongTrail(const Trail& trail, double distanceM,
                         double* headingX = nullptr, double* headingY = nullptr);

// Tracks IN_PATH/OUT_PATH state with hysteresis to avoid flicker at the
// boundary: crosses to OUT_PATH above outThresholdM, only clears back to
// IN_PATH below clearThresholdM.
class CorridorTracker {
public:
    CorridorTracker(double outThresholdM = 100.0, double clearThresholdM = 80.0)
        : outThresholdM_(outThresholdM), clearThresholdM_(clearThresholdM) {}

    // Call with the current fix and the nearest trail segment.
    // Returns true if OUT_PATH, false if IN_PATH.
    bool update(const GeoPoint& fix, const GeoPoint& segA, const GeoPoint& segB);

    // Call with the current fix and the whole trail. Returns true if OUT_PATH.
    bool update(const GeoPoint& fix, const Trail& trail);

    bool isOutOfPath() const { return outOfPath_; }
    double lastDistanceM() const { return lastDistanceM_; }

private:
    bool applyHysteresis(double dist);

    double outThresholdM_;
    double clearThresholdM_;
    bool outOfPath_ = false;
    double lastDistanceM_ = 0.0;
};

} // namespace mesh
