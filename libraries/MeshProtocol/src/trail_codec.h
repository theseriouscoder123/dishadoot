#pragma once
#include <cstdint>
#include <cstddef>
#include "corridor.h"

namespace mesh {

// A trail in the one form it takes on the wire and in flash, on every device.
// Canonical bytes, all little-endian:
//
//   [originLat:i32 deg*1e7][originLon:i32 deg*1e7][count:u16]
//   then count * [x:i16][y:i16]   -- whole metres east/north of the origin
//
// A trail's id is the CRC-32 of exactly those bytes. Nodes report the id they
// are checking against, so the Guide can tell when the group disagrees about
// where the path is. Mirrored by app/lib/trails/packed_trail.dart -- the two
// must produce identical bytes, and the tests on each side pin the same ids.

constexpr size_t MAX_TRAIL_POINTS = 200;
constexpr size_t TRAIL_NAME_MAX = 20;
constexpr size_t TRAIL_HEADER_BYTES = 10;

// Points per mesh CONFIG frame: 32-byte payload less
// [subtype:1][id:4][start:2][n:1] leaves 24 bytes, 4 per point.
constexpr uint8_t TRAIL_POINTS_PER_CHUNK = 6;

// IEEE 802.3 CRC-32 (the zlib/PNG one). "123456789" -> 0xCBF43926.
// Named apart from any platform crc32 so a sketch pulling in both still builds.
uint32_t trailCrc32(const uint8_t* data, size_t len);

struct PackedTrail {
    int32_t originLat7 = 0;
    int32_t originLon7 = 0;
    uint16_t count = 0;
    int16_t xy[MAX_TRAIL_POINTS][2] = {};

    GeoPoint origin() const;

    // CRC-32 of the canonical bytes, built incrementally so no second buffer
    // the size of the trail is needed.
    uint32_t id() const;

    // Rebuilds lat/lon points. Returns how many were written.
    size_t unpack(GeoPoint* out, size_t capacity) const;
};

// Quantises a compiled-in trail onto the same grid, so it has an id directly
// comparable with one uploaded from the phone. False if the trail is too long
// or reaches beyond the int16 grid.
bool packTrail(const Trail& trail, PackedTrail& out);

// Reassembles a trail arriving over the mesh in chunks. Chunks may arrive in
// any order and any number of times -- the Guide repeats the whole set until
// every node reports it holds the trail, so duplicates are the normal case.
class TrailAssembler {
public:
    void begin(uint32_t id, uint16_t count, int32_t originLat7, int32_t originLon7);

    // `xyLE` holds `n` points as [x:i16 LE][y:i16 LE]. Returns false (and
    // stores nothing) for a chunk from a different trail or out of range.
    bool addPoints(uint32_t id, uint16_t start, uint8_t n, const uint8_t* xyLE);

    bool active() const { return active_; }
    uint32_t id() const { return id_; }
    uint16_t expected() const { return trail_.count; }
    uint16_t received() const { return received_; }
    bool complete() const { return active_ && received_ == trail_.count; }

    // Complete, and the CRC of what arrived equals the advertised id. Only a
    // verified trail may replace the one a node is using.
    bool verified() const { return complete() && trail_.id() == id_; }

    const PackedTrail& trail() const { return trail_; }
    void reset();

private:
    PackedTrail trail_;
    uint32_t id_ = 0;
    bool active_ = false;
    uint16_t received_ = 0;
    uint8_t have_[(MAX_TRAIL_POINTS + 7) / 8] = {};
};

} // namespace mesh
