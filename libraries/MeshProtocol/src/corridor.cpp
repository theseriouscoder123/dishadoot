#include "corridor.h"
#include <cmath>

namespace mesh {

namespace {
constexpr double EARTH_RADIUS_M = 6371000.0;
constexpr double DEG_TO_RAD = 3.14159265358979323846 / 180.0;
} // namespace

void toLocalMeters(const GeoPoint& p, const GeoPoint& origin, double& x, double& y) {
    double latRad = origin.lat * DEG_TO_RAD;
    x = (p.lon - origin.lon) * DEG_TO_RAD * EARTH_RADIUS_M * cos(latRad);
    y = (p.lat - origin.lat) * DEG_TO_RAD * EARTH_RADIUS_M;
}

GeoPoint fromLocalMeters(double x, double y, const GeoPoint& origin) {
    double latRad = origin.lat * DEG_TO_RAD;
    GeoPoint out;
    out.lat = origin.lat + (y / (EARTH_RADIUS_M * DEG_TO_RAD));
    out.lon = origin.lon + (x / (EARTH_RADIUS_M * DEG_TO_RAD * cos(latRad)));
    return out;
}

double distanceToSegmentMeters(const GeoPoint& point, const GeoPoint& a, const GeoPoint& b) {
    double px, py, bx, by;
    toLocalMeters(point, a, px, py);
    toLocalMeters(b, a, bx, by); // a projects to (0, 0) by construction

    double lenSq = bx * bx + by * by;

    double t = 0.0;
    if (lenSq > 1e-9) {
        t = (px * bx + py * by) / lenSq;
        if (t < 0.0) t = 0.0;
        if (t > 1.0) t = 1.0;
    }

    double ddx = px - t * bx;
    double ddy = py - t * by;
    return sqrt(ddx * ddx + ddy * ddy);
}

double distanceToTrackMeters(const GeoPoint& point, const Trail& trail) {
    if (!trail.points || trail.count == 0) return -1.0;
    if (trail.count == 1) return distanceToSegmentMeters(point, trail.points[0], trail.points[0]);

    double best = distanceToSegmentMeters(point, trail.points[0], trail.points[1]);
    for (size_t i = 1; i + 1 < trail.count; ++i) {
        double d = distanceToSegmentMeters(point, trail.points[i], trail.points[i + 1]);
        if (d < best) best = d;
    }
    return best;
}

double trailLengthMeters(const Trail& trail) {
    if (!trail.points || trail.count < 2) return 0.0;
    double total = 0.0;
    for (size_t i = 0; i + 1 < trail.count; ++i) {
        double dx, dy;
        toLocalMeters(trail.points[i + 1], trail.points[i], dx, dy);
        total += sqrt(dx * dx + dy * dy);
    }
    return total;
}

GeoPoint pointAlongTrail(const Trail& trail, double distanceM,
                         double* headingX, double* headingY) {
    if (!trail.points || trail.count == 0) return GeoPoint{0.0, 0.0};
    if (trail.count == 1) {
        if (headingX) *headingX = 0.0;
        if (headingY) *headingY = 1.0;
        return trail.points[0];
    }
    if (distanceM < 0.0) distanceM = 0.0;

    double travelled = 0.0;
    for (size_t i = 0; i + 1 < trail.count; ++i) {
        double dx, dy;
        toLocalMeters(trail.points[i + 1], trail.points[i], dx, dy);
        double segLen = sqrt(dx * dx + dy * dy);
        if (segLen < 1e-6) continue;

        bool lastSegment = (i + 2 == trail.count);
        if (distanceM <= travelled + segLen || lastSegment) {
            double into = distanceM - travelled;
            if (into > segLen) into = segLen; // clamp past the end of the trail
            double t = into / segLen;
            if (headingX) *headingX = dx / segLen;
            if (headingY) *headingY = dy / segLen;
            return fromLocalMeters(t * dx, t * dy, trail.points[i]);
        }
        travelled += segLen;
    }

    if (headingX) *headingX = 0.0;
    if (headingY) *headingY = 1.0;
    return trail.points[trail.count - 1];
}

bool CorridorTracker::applyHysteresis(double dist) {
    lastDistanceM_ = dist;
    if (!outOfPath_ && dist > outThresholdM_) {
        outOfPath_ = true;
    } else if (outOfPath_ && dist < clearThresholdM_) {
        outOfPath_ = false;
    }
    // else: inside the hysteresis band — hold current state
    return outOfPath_;
}

bool CorridorTracker::update(const GeoPoint& fix, const GeoPoint& segA, const GeoPoint& segB) {
    return applyHysteresis(distanceToSegmentMeters(fix, segA, segB));
}

bool CorridorTracker::update(const GeoPoint& fix, const Trail& trail) {
    double dist = distanceToTrackMeters(fix, trail);
    if (dist < 0.0) return outOfPath_; // no trail loaded: hold state
    return applyHysteresis(dist);
}

} // namespace mesh
