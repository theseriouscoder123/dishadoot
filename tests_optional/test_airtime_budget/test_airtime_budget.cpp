#include <unity.h>
#include "airtime_budget.h"
#include "lora_airtime.h"
#include "lora_params.h"

using namespace mesh;

static constexpr uint32_t HOUR_MS = 3600000;

void test_fresh_budget_is_the_whole_allowance() {
    AirtimeBudget b(HOUR_MS, 10); // 1%
    // 1% of an hour is 36 seconds.
    TEST_ASSERT_EQUAL_UINT32(36000000, b.budgetUs());
    TEST_ASSERT_EQUAL_UINT32(0, b.usedUs(0));
    TEST_ASSERT_EQUAL_UINT32(36000000, b.remainingUs(0));
}

void test_recording_consumes_the_budget() {
    AirtimeBudget b(HOUR_MS, 10);
    b.record(1000, 5000000);
    TEST_ASSERT_EQUAL_UINT32(5000000, b.usedUs(1000));
    TEST_ASSERT_EQUAL_UINT32(31000000, b.remainingUs(1000));
}

void test_transmission_is_refused_once_the_budget_is_gone() {
    AirtimeBudget b(HOUR_MS, 10);
    b.record(0, 36000000); // the whole allowance at once
    TEST_ASSERT_FALSE(b.canTransmit(1000, 1));
    TEST_ASSERT_EQUAL_UINT32(0, b.remainingUs(1000));
}

void test_exactly_filling_the_budget_is_allowed() {
    AirtimeBudget b(HOUR_MS, 10);
    TEST_ASSERT_TRUE(b.canTransmit(0, 36000000));
    TEST_ASSERT_FALSE(b.canTransmit(0, 36000001));
}

void test_airtime_ages_out_of_the_window() {
    AirtimeBudget b(HOUR_MS, 10);
    b.record(0, 20000000);
    TEST_ASSERT_EQUAL_UINT32(20000000, b.usedUs(0));
    // Half an hour on, it is still inside the window.
    TEST_ASSERT_EQUAL_UINT32(20000000, b.usedUs(HOUR_MS / 2));
    // Past the window, it is gone.
    TEST_ASSERT_EQUAL_UINT32(0, b.usedUs(HOUR_MS + 60000));
}

void test_window_ages_gradually_not_all_at_once() {
    AirtimeBudget b(HOUR_MS, 10);
    // One second of airtime every minute for ten minutes.
    for (uint32_t i = 0; i < 10; ++i) b.record(i * 60000, 1000000);
    TEST_ASSERT_EQUAL_UINT32(10000000, b.usedUs(9 * 60000));

    // At 55 minutes nothing has aged out yet: the window is a full hour, so it
    // still reaches back past the first record.
    TEST_ASSERT_EQUAL_UINT32(10000000, b.usedUs(55 * 60000));

    // At 65 minutes the earliest few have fallen off the back but the later
    // ones have not -- the window slides, it does not reset.
    uint32_t used = b.usedUs(65 * 60000);
    TEST_ASSERT_TRUE(used > 0);
    TEST_ASSERT_TRUE(used < 10000000);
}

void test_a_long_silence_clears_the_whole_window() {
    AirtimeBudget b(HOUR_MS, 10);
    b.record(0, 30000000);
    // Days later -- the fast path that clears every bucket at once.
    TEST_ASSERT_EQUAL_UINT32(0, b.usedUs(10u * 24 * HOUR_MS));
    TEST_ASSERT_TRUE(b.canTransmit(10u * 24 * HOUR_MS, 36000000));
}

// A node left running all season passes the 49.7-day millis() wrap. Getting
// this wrong would hand it an unlimited budget, or none at all, exactly once
// per wrap -- the kind of fault that only ever shows up in the field.
void test_survives_the_millis_wrap() {
    AirtimeBudget b(HOUR_MS, 10);
    const uint32_t beforeWrap = 0xFFFFFFFFu - 30000; // 30 s before wrapping
    b.record(beforeWrap, 5000000);
    TEST_ASSERT_EQUAL_UINT32(5000000, b.usedUs(beforeWrap));

    // 60 s later, which is 30 s past the wrap.
    const uint32_t afterWrap = beforeWrap + 60000; // wraps by design
    TEST_ASSERT_EQUAL_UINT32(5000000, b.usedUs(afterWrap));
    TEST_ASSERT_TRUE(b.canTransmit(afterWrap, 1000000));
}

void test_reset_empties_the_window() {
    AirtimeBudget b(HOUR_MS, 10);
    b.record(0, 10000000);
    b.reset();
    TEST_ASSERT_EQUAL_UINT32(0, b.usedUs(0));
}

void test_a_ten_percent_limit_is_ten_times_the_allowance() {
    AirtimeBudget one(HOUR_MS, 10);
    AirtimeBudget ten(HOUR_MS, 100);
    TEST_ASSERT_EQUAL_UINT32(one.budgetUs() * 10, ten.budgetUs());
}

// The point of all of this, in one test: polling every 5 seconds at long range
// burns far more than a 1% duty cycle allows. If the project ends up on a band
// that imposes one, the poll interval is not a free choice.
void test_five_second_polling_at_long_range_blows_a_one_percent_budget() {
    AirtimeBudget b(HOUR_MS, 10);
    const uint32_t round = pollRoundUs(LORA_LONG, 7, 6, 20);

    uint32_t t = 0;
    uint32_t sent = 0;
    while (b.canTransmit(t, round)) {
        b.record(t, round);
        sent++;
        t += 5000;
        if (t > HOUR_MS) break; // an hour of polling would be 720 rounds
    }
    // It runs out long before the hour is up.
    TEST_ASSERT_TRUE(sent < 20);
    TEST_ASSERT_TRUE(t < HOUR_MS);
}

void test_the_same_polling_is_fine_at_short_range() {
    AirtimeBudget b(HOUR_MS, 100); // 10%
    const uint32_t round = pollRoundUs(LORA_FAST, 7, 6, 20);
    TEST_ASSERT_TRUE(b.canTransmit(0, round));
    // An hour of 30-second polling fits comfortably.
    uint32_t t = 0;
    for (int i = 0; i < 120; ++i) {
        TEST_ASSERT_TRUE(b.canTransmit(t, round));
        b.record(t, round);
        t += 30000;
    }
}

void setUp(void) {}
void tearDown(void) {}

int main(int argc, char** argv) {
    UNITY_BEGIN();
    RUN_TEST(test_fresh_budget_is_the_whole_allowance);
    RUN_TEST(test_recording_consumes_the_budget);
    RUN_TEST(test_transmission_is_refused_once_the_budget_is_gone);
    RUN_TEST(test_exactly_filling_the_budget_is_allowed);
    RUN_TEST(test_airtime_ages_out_of_the_window);
    RUN_TEST(test_window_ages_gradually_not_all_at_once);
    RUN_TEST(test_a_long_silence_clears_the_whole_window);
    RUN_TEST(test_survives_the_millis_wrap);
    RUN_TEST(test_reset_empties_the_window);
    RUN_TEST(test_a_ten_percent_limit_is_ten_times_the_allowance);
    RUN_TEST(test_five_second_polling_at_long_range_blows_a_one_percent_budget);
    RUN_TEST(test_the_same_polling_is_fine_at_short_range);
    return UNITY_END();
}
