#include <unity.h>
#include "dedup.h"

using namespace mesh;

void test_first_seen_is_not_duplicate() {
    DedupCache cache;
    TEST_ASSERT_FALSE(cache.isDuplicate(1, 100, 0));
}

void test_repeat_within_window_is_duplicate() {
    DedupCache cache; // default 60s window
    cache.isDuplicate(1, 100, 0);
    bool dup = cache.isDuplicate(1, 100, 5000); // 5s later
    TEST_ASSERT_TRUE(dup);
}

void test_repeat_after_window_is_not_duplicate() {
    DedupCache cache(1000); // 1s window for this test
    cache.isDuplicate(1, 100, 0);
    bool dup = cache.isDuplicate(1, 100, 2000); // 2s later, window expired
    TEST_ASSERT_FALSE(dup);
}

void test_different_seq_is_not_duplicate() {
    DedupCache cache;
    cache.isDuplicate(1, 100, 0);
    bool dup = cache.isDuplicate(1, 101, 100);
    TEST_ASSERT_FALSE(dup);
}

void setUp(void) {}
void tearDown(void) {}

int main(int argc, char** argv) {
    UNITY_BEGIN();
    RUN_TEST(test_first_seen_is_not_duplicate);
    RUN_TEST(test_repeat_within_window_is_duplicate);
    RUN_TEST(test_repeat_after_window_is_not_duplicate);
    RUN_TEST(test_different_seq_is_not_duplicate);
    return UNITY_END();
}
