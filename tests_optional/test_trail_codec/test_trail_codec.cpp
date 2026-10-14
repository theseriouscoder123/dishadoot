#include <unity.h>
#include <cstring>
#include "trail_codec.h"
#include "trails.h"

using namespace mesh;

// Pinned ids of the compiled-in trails. app/test/trails_test.dart asserts the
// same three values from the bundled GPX copies: if the C++ and Dart encoders
// ever disagree on a single byte, one of the two suites fails.
static const uint32_t RIDGE_LINE_ID = 0x89CF4BDA;
static const uint32_t VALLEY_LOOP_ID = 0x36017CF4;
static const uint32_t SWITCHBACK_ID = 0x7008D652;

void test_crc_check_value() {
    const char* s = "123456789";
    TEST_ASSERT_EQUAL_HEX32(0xCBF43926, trailCrc32((const uint8_t*)s, strlen(s)));
}

void test_compiled_trail_ids_match_the_app() {
    PackedTrail p;
    TEST_ASSERT_TRUE(packTrail(trails::ALL[0], p));
    TEST_ASSERT_EQUAL_HEX32(RIDGE_LINE_ID, p.id());
    TEST_ASSERT_TRUE(packTrail(trails::ALL[1], p));
    TEST_ASSERT_EQUAL_HEX32(VALLEY_LOOP_ID, p.id());
    TEST_ASSERT_TRUE(packTrail(trails::ALL[2], p));
    TEST_ASSERT_EQUAL_HEX32(SWITCHBACK_ID, p.id());
}

void test_unpack_is_within_a_metre() {
    PackedTrail p;
    TEST_ASSERT_TRUE(packTrail(trails::ALL[1], p));
    GeoPoint out[MAX_TRAIL_POINTS];
    size_t n = p.unpack(out, MAX_TRAIL_POINTS);
    TEST_ASSERT_EQUAL(trails::ALL[1].count, n);
    for (size_t i = 0; i < n; i++) {
        double x, y;
        toLocalMeters(out[i], trails::ALL[1].points[i], x, y);
        TEST_ASSERT_TRUE(x * x + y * y < 0.71 * 0.71);
    }
}

// Splits a packed trail into mesh-sized chunks exactly as the Guide does.
static void chunk(const PackedTrail& p, uint16_t start, uint8_t& n, uint8_t* buf) {
    n = TRAIL_POINTS_PER_CHUNK;
    if (start + n > p.count) n = p.count - start;
    for (uint8_t k = 0; k < n; k++) {
        uint16_t x = (uint16_t)p.xy[start + k][0], y = (uint16_t)p.xy[start + k][1];
        buf[k * 4] = x & 0xFF;
        buf[k * 4 + 1] = x >> 8;
        buf[k * 4 + 2] = y & 0xFF;
        buf[k * 4 + 3] = y >> 8;
    }
}

void test_assembler_out_of_order_with_duplicates() {
    PackedTrail src;
    TEST_ASSERT_TRUE(packTrail(trails::ALL[1], src)); // 14 points -> 3 chunks
    uint32_t id = src.id();

    TrailAssembler a;
    a.begin(id, src.count, src.originLat7, src.originLon7);

    uint8_t buf[24], n;
    uint16_t order[] = {12, 0, 6, 0, 12}; // last chunk first, then repeats
    for (uint16_t s : order) {
        chunk(src, s, n, buf);
        TEST_ASSERT_TRUE(a.addPoints(id, s, n, buf));
    }
    TEST_ASSERT_EQUAL(14, a.received());
    TEST_ASSERT_TRUE(a.complete());
    TEST_ASSERT_TRUE(a.verified());
    TEST_ASSERT_EQUAL_HEX32(VALLEY_LOOP_ID, a.trail().id());
}

void test_repeated_begin_keeps_progress() {
    PackedTrail src;
    packTrail(trails::ALL[1], src);
    uint32_t id = src.id();

    TrailAssembler a;
    a.begin(id, src.count, src.originLat7, src.originLon7);
    uint8_t buf[24], n;
    chunk(src, 0, n, buf);
    a.addPoints(id, 0, n, buf);

    // The carousel sends BEGIN again at the start of every pass.
    a.begin(id, src.count, src.originLat7, src.originLon7);
    TEST_ASSERT_EQUAL(6, a.received());
}

void test_new_trail_discards_the_old_one() {
    PackedTrail ridge, valley;
    packTrail(trails::ALL[0], ridge);
    packTrail(trails::ALL[1], valley);

    TrailAssembler a;
    a.begin(ridge.id(), ridge.count, ridge.originLat7, ridge.originLon7);
    uint8_t buf[24], n;
    chunk(ridge, 0, n, buf);
    a.addPoints(ridge.id(), 0, n, buf);

    a.begin(valley.id(), valley.count, valley.originLat7, valley.originLon7);
    TEST_ASSERT_EQUAL(0, a.received());
    // A late chunk from the abandoned trail must not leak into the new one.
    TEST_ASSERT_FALSE(a.addPoints(ridge.id(), 6, n, buf));
}

void test_corrupted_point_fails_verification() {
    PackedTrail src;
    packTrail(trails::ALL[2], src);
    uint32_t id = src.id();

    TrailAssembler a;
    a.begin(id, src.count, src.originLat7, src.originLon7);
    uint8_t buf[24], n;
    for (uint16_t s = 0; s < src.count; s += TRAIL_POINTS_PER_CHUNK) {
        chunk(src, s, n, buf);
        if (s == 0) buf[0] ^= 0x01; // one flipped bit in flight
        a.addPoints(id, s, n, buf);
    }
    TEST_ASSERT_TRUE(a.complete());
    TEST_ASSERT_FALSE(a.verified());
}

void test_rejects_out_of_range_chunk() {
    PackedTrail src;
    packTrail(trails::ALL[2], src); // 9 points
    TrailAssembler a;
    a.begin(src.id(), src.count, src.originLat7, src.originLon7);
    uint8_t buf[24] = {};
    TEST_ASSERT_FALSE(a.addPoints(src.id(), 6, 6, buf)); // would reach index 11
    TEST_ASSERT_EQUAL(0, a.received());
}

void test_pack_refuses_far_trail() {
    GeoPoint pts[] = {{18.5, 73.8}, {18.9, 73.8}}; // ~44 km north
    Trail far{"far", pts, 2};
    PackedTrail p;
    TEST_ASSERT_FALSE(packTrail(far, p));
}

int main() {
    UNITY_BEGIN();
    RUN_TEST(test_crc_check_value);
    RUN_TEST(test_compiled_trail_ids_match_the_app);
    RUN_TEST(test_unpack_is_within_a_metre);
    RUN_TEST(test_assembler_out_of_order_with_duplicates);
    RUN_TEST(test_repeated_begin_keeps_progress);
    RUN_TEST(test_new_trail_discards_the_old_one);
    RUN_TEST(test_corrupted_point_fails_verification);
    RUN_TEST(test_rejects_out_of_range_chunk);
    RUN_TEST(test_pack_refuses_far_trail);
    return UNITY_END();
}
