#include <unity.h>
#include "corridor.h"

using namespace mesh;

void test_on_path_stays_in_path() {
    CorridorTracker tracker;
    GeoPoint segA{12.9716, 77.5946};
    GeoPoint segB{12.9816, 77.5946}; // ~1.1km north

    GeoPoint onPath{12.9760, 77.5946}; // sits right on the line
    bool outOfPath = tracker.update(onPath, segA, segB);
    TEST_ASSERT_FALSE(outOfPath);
}

void test_far_point_triggers_out_of_path() {
    CorridorTracker tracker;
    GeoPoint segA{12.9716, 77.5946};
    GeoPoint segB{12.9816, 77.5946};

    // ~0.002 deg longitude at this latitude is roughly 215m, beyond the 100m threshold.
    GeoPoint farPoint{12.9760, 77.5966};
    bool outOfPath = tracker.update(farPoint, segA, segB);
    TEST_ASSERT_TRUE(outOfPath);
}

void test_hysteresis_prevents_flicker() {
    CorridorTracker tracker; // out=100m, clear=80m
    GeoPoint segA{12.9716, 77.5946};
    GeoPoint segB{12.9816, 77.5946};

    GeoPoint farPoint{12.9760, 77.5966}; // ~215m off -> OUT_PATH
    TEST_ASSERT_TRUE(tracker.update(farPoint, segA, segB));

    // ~90m off: inside the hysteresis band (between 80 and 100) -> should NOT clear yet.
    GeoPoint midPoint{12.9760, 77.5955};
    bool stillOut = tracker.update(midPoint, segA, segB);
    TEST_ASSERT_TRUE(stillOut);
}

void setUp(void) {}
void tearDown(void) {}

int main(int argc, char** argv) {
    UNITY_BEGIN();
    RUN_TEST(test_on_path_stays_in_path);
    RUN_TEST(test_far_point_triggers_out_of_path);
    RUN_TEST(test_hysteresis_prevents_flicker);
    return UNITY_END();
}
