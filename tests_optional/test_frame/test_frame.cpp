#include <unity.h>
#include "frame.h"

using namespace mesh;

void test_encode_decode_roundtrip() {
    Frame f{};
    f.msgType = MsgType::STATUS;
    f.srcId = 3;
    f.destId = BROADCAST_ID;
    f.seq = 1234;
    f.ttl = 5;
    f.payloadLen = 4;
    f.payload[0] = 0xDE;
    f.payload[1] = 0xAD;
    f.payload[2] = 0xBE;
    f.payload[3] = 0xEF;

    uint8_t buf[MAX_FRAME_LEN];
    size_t written = f.encode(buf, sizeof(buf));
    TEST_ASSERT_EQUAL(HEADER_LEN + 4, written);

    Frame decoded{};
    bool ok = Frame::decode(buf, written, decoded);
    TEST_ASSERT_TRUE(ok);
    TEST_ASSERT_EQUAL(static_cast<uint8_t>(MsgType::STATUS), static_cast<uint8_t>(decoded.msgType));
    TEST_ASSERT_EQUAL(3, decoded.srcId);
    TEST_ASSERT_EQUAL(BROADCAST_ID, decoded.destId);
    TEST_ASSERT_EQUAL(1234, decoded.seq);
    TEST_ASSERT_EQUAL(5, decoded.ttl);
    TEST_ASSERT_EQUAL(4, decoded.payloadLen);
    TEST_ASSERT_EQUAL_UINT8_ARRAY(f.payload, decoded.payload, 4);
}

void test_decode_rejects_short_buffer() {
    uint8_t buf[3] = {0, 0, 0};
    Frame decoded{};
    bool ok = Frame::decode(buf, sizeof(buf), decoded);
    TEST_ASSERT_FALSE(ok);
}

void test_encode_rejects_oversized_payload() {
    Frame f{};
    f.msgType = MsgType::STATUS;
    f.payloadLen = MAX_PAYLOAD_LEN + 1; // invalid on purpose
    uint8_t buf[MAX_FRAME_LEN];
    size_t written = f.encode(buf, sizeof(buf));
    TEST_ASSERT_EQUAL(0, written);
}

void setUp(void) {}
void tearDown(void) {}

int main(int argc, char** argv) {
    UNITY_BEGIN();
    RUN_TEST(test_encode_decode_roundtrip);
    RUN_TEST(test_decode_rejects_short_buffer);
    RUN_TEST(test_encode_rejects_oversized_payload);
    return UNITY_END();
}
