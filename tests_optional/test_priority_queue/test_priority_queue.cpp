#include <unity.h>
#include "priority_queue.h"

using namespace mesh;

Frame makeFrame(MsgType t, uint8_t src) {
    Frame f{};
    f.msgType = t;
    f.srcId = src;
    f.destId = BROADCAST_ID;
    f.seq = 0;
    f.ttl = 3;
    f.payloadLen = 0;
    return f;
}

void test_sos_pops_before_status_and_poll() {
    PriorityQueue q;
    q.push(makeFrame(MsgType::POLL, 1));
    q.push(makeFrame(MsgType::STATUS, 2));
    q.push(makeFrame(MsgType::SOS, 3));

    Frame out{};
    TEST_ASSERT_TRUE(q.pop(out));
    TEST_ASSERT_EQUAL(static_cast<uint8_t>(MsgType::SOS), static_cast<uint8_t>(out.msgType));

    TEST_ASSERT_TRUE(q.pop(out));
    TEST_ASSERT_EQUAL(static_cast<uint8_t>(MsgType::STATUS), static_cast<uint8_t>(out.msgType));

    TEST_ASSERT_TRUE(q.pop(out));
    TEST_ASSERT_EQUAL(static_cast<uint8_t>(MsgType::POLL), static_cast<uint8_t>(out.msgType));
}

void test_pop_empty_queue_fails() {
    PriorityQueue q;
    Frame out{};
    TEST_ASSERT_FALSE(q.pop(out));
}

void test_queue_full_rejects_equal_priority_push() {
    PriorityQueue q;
    for (size_t i = 0; i < PriorityQueue::CAPACITY; ++i) {
        TEST_ASSERT_TRUE(q.push(makeFrame(MsgType::POLL, 1)));
    }
    TEST_ASSERT_FALSE(q.push(makeFrame(MsgType::POLL, 1)));
}

void test_full_queue_evicts_lowest_priority_for_sos() {
    PriorityQueue q;
    for (size_t i = 0; i < PriorityQueue::CAPACITY; ++i) {
        TEST_ASSERT_TRUE(q.push(makeFrame(MsgType::STATUS, 1)));
    }

    TEST_ASSERT_TRUE(q.push(makeFrame(MsgType::SOS, 9)));
    TEST_ASSERT_EQUAL(PriorityQueue::CAPACITY, q.size());

    Frame out{};
    TEST_ASSERT_TRUE(q.pop(out));
    TEST_ASSERT_EQUAL(static_cast<uint8_t>(MsgType::SOS), static_cast<uint8_t>(out.msgType));
    TEST_ASSERT_EQUAL(9, out.srcId);
}

void test_full_queue_evicts_the_worst_entry_not_the_first() {
    PriorityQueue q;
    q.push(makeFrame(MsgType::STATUS, 1));
    for (size_t i = 1; i < PriorityQueue::CAPACITY; ++i) {
        TEST_ASSERT_TRUE(q.push(makeFrame(MsgType::POLL, 2)));
    }

    TEST_ASSERT_TRUE(q.push(makeFrame(MsgType::SOS, 9)));

    Frame out{};
    TEST_ASSERT_TRUE(q.pop(out));
    TEST_ASSERT_EQUAL(static_cast<uint8_t>(MsgType::SOS), static_cast<uint8_t>(out.msgType));

    // The STATUS outranks POLL, so it must have survived the eviction.
    TEST_ASSERT_TRUE(q.pop(out));
    TEST_ASSERT_EQUAL(static_cast<uint8_t>(MsgType::STATUS), static_cast<uint8_t>(out.msgType));
}

void setUp(void) {}
void tearDown(void) {}

int main(int argc, char** argv) {
    UNITY_BEGIN();
    RUN_TEST(test_sos_pops_before_status_and_poll);
    RUN_TEST(test_pop_empty_queue_fails);
    RUN_TEST(test_queue_full_rejects_equal_priority_push);
    RUN_TEST(test_full_queue_evicts_lowest_priority_for_sos);
    RUN_TEST(test_full_queue_evicts_the_worst_entry_not_the_first);
    return UNITY_END();
}
