#include <unity.h>
#include "lora_airtime.h"
#include "lora_params.h"

using namespace mesh;

// The reference values below are the Semtech formula as implemented by the
// widely used airtime calculators (and by RadioLib's getTimeOnAir), rounded to
// the millisecond. They are the point of this suite: if the arithmetic drifts,
// every scheduling decision built on it silently becomes wrong.

static uint32_t toaMs(const LoraConfig& cfg, uint8_t bytes) {
    return (timeOnAirUs(cfg, bytes) + 500) / 1000;
}

void test_symbol_time_doubles_with_spreading_factor() {
    LoraConfig c;
    c.bandwidthHz = 125000;
    c.spreadingFactor = 7;
    uint32_t sf7 = symbolTimeUs(c);
    c.spreadingFactor = 8;
    TEST_ASSERT_EQUAL_UINT32(sf7 * 2, symbolTimeUs(c));
    // SF7 at 125 kHz is the familiar 1.024 ms.
    TEST_ASSERT_EQUAL_UINT32(1024, sf7);
}

void test_known_airtime_sf7_125k_20_bytes() {
    // 20-byte payload, SF7/125k/CR4-5, 8-symbol preamble, explicit header, CRC.
    TEST_ASSERT_EQUAL_UINT32(57, toaMs(LORA_FAST, 20));
}

void test_known_airtime_sf12_125k_20_bytes() {
    TEST_ASSERT_EQUAL_UINT32(1319, toaMs(LORA_EXTREME, 20));
}

void test_low_data_rate_optimisation_is_automatic() {
    LoraConfig c;
    c.bandwidthHz = 125000;
    c.spreadingFactor = 10;
    TEST_ASSERT_FALSE(c.lowDataRateOptimize()); // 8.192 ms symbol
    c.spreadingFactor = 11;
    TEST_ASSERT_TRUE(c.lowDataRateOptimize()); // 16.384 ms symbol, over the line
    c.spreadingFactor = 12;
    TEST_ASSERT_TRUE(c.lowDataRateOptimize());
}

void test_wider_bandwidth_is_proportionally_faster() {
    LoraConfig narrow = LORA_LONG;
    LoraConfig wide = LORA_LONG;
    wide.bandwidthHz = 250000;
    // Doubling the bandwidth halves every symbol, so it halves the packet.
    TEST_ASSERT_UINT32_WITHIN(2, timeOnAirUs(narrow, 27) / 2, timeOnAirUs(wide, 27));
}

void test_longer_coding_rate_costs_airtime() {
    LoraConfig fast = LORA_BALANCED;
    LoraConfig robust = LORA_BALANCED;
    robust.codingRate = CodingRate::CR4_8;
    TEST_ASSERT_TRUE(timeOnAirUs(robust, 27) > timeOnAirUs(fast, 27));
}

void test_frame_airtime_includes_the_mesh_header() {
    // A 20-byte STATUS payload is 27 bytes on the air.
    TEST_ASSERT_EQUAL_UINT32(timeOnAirUs(LORA_LONG, HEADER_LEN + 20),
                             frameTimeOnAirUs(LORA_LONG, 20));
}

void test_frame_airtime_clamps_an_oversized_payload() {
    TEST_ASSERT_EQUAL_UINT32(frameTimeOnAirUs(LORA_LONG, MAX_PAYLOAD_LEN),
                             frameTimeOnAirUs(LORA_LONG, 200));
}

// The finding that drove this whole exercise: at the spreading factor you would
// actually choose for range, a poll round costs more than three seconds of
// airtime -- so the app's 2-second minimum poll interval is not merely tight,
// it is impossible. This test is here to fail loudly if someone later "fixes"
// the arithmetic in a way that makes the problem disappear.
void test_poll_round_exceeds_the_apps_minimum_interval_at_long_range() {
    uint32_t roundUs = pollRoundUs(LORA_LONG, 7, 6, 20);
    TEST_ASSERT_TRUE(roundUs > 3000000);
    TEST_ASSERT_TRUE(roundUs < 3500000);
}

void test_poll_round_is_affordable_at_short_range() {
    uint32_t roundUs = pollRoundUs(LORA_FAST, 7, 6, 20);
    TEST_ASSERT_TRUE(roundUs < 600000); // comfortably inside a 5 s cadence
}

void test_poll_round_grows_with_the_group() {
    uint32_t three = pollRoundUs(LORA_BALANCED, 3, 6, 20);
    uint32_t seven = pollRoundUs(LORA_BALANCED, 7, 6, 20);
    TEST_ASSERT_TRUE(seven > three);
    // Four extra nodes means four extra STATUS frames, exactly.
    TEST_ASSERT_EQUAL_UINT32(4 * frameTimeOnAirUs(LORA_BALANCED, 20), seven - three);
}

void test_bitrate_matches_the_datasheet_figure() {
    // SF7/125k/CR4-5 is the textbook 5469 bps.
    TEST_ASSERT_UINT32_WITHIN(2, 5469, bitrateBps(LORA_FAST));
}

void test_zero_bandwidth_does_not_divide_by_zero() {
    LoraConfig c = LORA_FAST;
    c.bandwidthHz = 0;
    TEST_ASSERT_EQUAL_UINT32(0, symbolTimeUs(c));
    TEST_ASSERT_EQUAL_UINT32(0, timeOnAirUs(c, 20));
}

void setUp(void) {}
void tearDown(void) {}

int main(int argc, char** argv) {
    UNITY_BEGIN();
    RUN_TEST(test_symbol_time_doubles_with_spreading_factor);
    RUN_TEST(test_known_airtime_sf7_125k_20_bytes);
    RUN_TEST(test_known_airtime_sf12_125k_20_bytes);
    RUN_TEST(test_low_data_rate_optimisation_is_automatic);
    RUN_TEST(test_wider_bandwidth_is_proportionally_faster);
    RUN_TEST(test_longer_coding_rate_costs_airtime);
    RUN_TEST(test_frame_airtime_includes_the_mesh_header);
    RUN_TEST(test_frame_airtime_clamps_an_oversized_payload);
    RUN_TEST(test_poll_round_exceeds_the_apps_minimum_interval_at_long_range);
    RUN_TEST(test_poll_round_is_affordable_at_short_range);
    RUN_TEST(test_poll_round_grows_with_the_group);
    RUN_TEST(test_bitrate_matches_the_datasheet_figure);
    RUN_TEST(test_zero_bandwidth_does_not_divide_by_zero);
    return UNITY_END();
}
