#include "trail_codec.h"
#include <cmath>
#include <cstring>

namespace mesh {

namespace {

uint32_t crcTable[256];
bool crcTableReady = false;

void buildCrcTable() {
    for (uint32_t n = 0; n < 256; n++) {
        uint32_t c = n;
        for (int k = 0; k < 8; k++) c = (c & 1) ? 0xEDB88320u ^ (c >> 1) : c >> 1;
        crcTable[n] = c;
    }
    crcTableReady = true;
}

// Raw running state; callers start at 0xFFFFFFFF and invert at the end.
uint32_t crcFeed(uint32_t c, const uint8_t* data, size_t len) {
    if (!crcTableReady) buildCrcTable();
    for (size_t i = 0; i < len; i++) c = crcTable[(c ^ data[i]) & 0xFF] ^ (c >> 8);
    return c;
}

// Explicit little-endian writes rather than memcpy of the host integer, so the
// encoding is defined by this file and not by whichever CPU runs it.
void putLE16(uint8_t* p, uint16_t v) {
    p[0] = v & 0xFF;
    p[1] = v >> 8;
}

void putLE32(uint8_t* p, uint32_t v) {
    for (int i = 0; i < 4; i++) p[i] = (v >> (8 * i)) & 0xFF;
}

int16_t getLE16(const uint8_t* p) {
    return (int16_t)(uint16_t)(p[0] | (p[1] << 8));
}

} // namespace

uint32_t trailCrc32(const uint8_t* data, size_t len) {
    return crcFeed(0xFFFFFFFFu, data, len) ^ 0xFFFFFFFFu;
}

GeoPoint PackedTrail::origin() const {
    return GeoPoint{originLat7 / 1e7, originLon7 / 1e7};
}

uint32_t PackedTrail::id() const {
    uint8_t head[TRAIL_HEADER_BYTES];
    putLE32(head, (uint32_t)originLat7);
    putLE32(head + 4, (uint32_t)originLon7);
    putLE16(head + 8, count);
    uint32_t c = crcFeed(0xFFFFFFFFu, head, sizeof(head));

    for (uint16_t i = 0; i < count; i++) {
        uint8_t pt[4];
        putLE16(pt, (uint16_t)xy[i][0]);
        putLE16(pt + 2, (uint16_t)xy[i][1]);
        c = crcFeed(c, pt, 4);
    }
    return c ^ 0xFFFFFFFFu;
}

size_t PackedTrail::unpack(GeoPoint* out, size_t capacity) const {
    GeoPoint o = origin();
    size_t n = count < capacity ? count : capacity;
    for (size_t i = 0; i < n; i++) out[i] = fromLocalMeters(xy[i][0], xy[i][1], o);
    return n;
}

bool packTrail(const Trail& trail, PackedTrail& out) {
    if (!trail.points || trail.count < 2 || trail.count > MAX_TRAIL_POINTS) return false;

    out.originLat7 = (int32_t)llround(trail.points[0].lat * 1e7);
    out.originLon7 = (int32_t)llround(trail.points[0].lon * 1e7);
    out.count = (uint16_t)trail.count;
    GeoPoint o = out.origin();

    for (size_t i = 0; i < trail.count; i++) {
        double x, y;
        toLocalMeters(trail.points[i], o, x, y);
        long long qx = llround(x), qy = llround(y);
        if (qx < -32767 || qx > 32767 || qy < -32767 || qy > 32767) return false;
        out.xy[i][0] = (int16_t)qx;
        out.xy[i][1] = (int16_t)qy;
    }
    return true;
}

void TrailAssembler::reset() {
    trail_ = PackedTrail();
    id_ = 0;
    active_ = false;
    received_ = 0;
    memset(have_, 0, sizeof(have_));
}

void TrailAssembler::begin(uint32_t id, uint16_t count, int32_t originLat7, int32_t originLon7) {
    // The Guide repeats BEGIN on every pass of the carousel. Restarting on each
    // one would throw away the chunks that already arrived and a node on a weak
    // link would never finish, so the same id is a no-op.
    if (active_ && id == id_ && count == trail_.count) return;

    reset();
    if (count < 2 || count > MAX_TRAIL_POINTS) return;
    id_ = id;
    trail_.originLat7 = originLat7;
    trail_.originLon7 = originLon7;
    trail_.count = count;
    active_ = true;
}

bool TrailAssembler::addPoints(uint32_t id, uint16_t start, uint8_t n, const uint8_t* xyLE) {
    if (!active_ || id != id_ || n == 0) return false;
    if ((uint32_t)start + n > trail_.count) return false;

    for (uint8_t k = 0; k < n; k++) {
        uint16_t i = start + k;
        trail_.xy[i][0] = getLE16(xyLE + k * 4);
        trail_.xy[i][1] = getLE16(xyLE + k * 4 + 2);
        uint8_t bit = 1u << (i % 8);
        if (!(have_[i / 8] & bit)) {
            have_[i / 8] |= bit;
            received_++;
        }
    }
    return true;
}

} // namespace mesh
