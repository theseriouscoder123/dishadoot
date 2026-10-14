#include <unity.h>
#include <string.h>

#include "radio.h"
#include "radio_lora.h"
#include "lora_params.h"

using namespace mesh;

// ---------------------------------------------------------------- framing

void test_wire_round_trip_preserves_the_frame() {
    Frame f;
    f.msgType = MsgType::STATUS;
    f.srcId = 3;
    f.destId = 1;
    f.seq = 4242;
    f.ttl = 2;
    f.payloadLen = 4;
    const uint8_t body[4] = {0xDE, 0xAD, 0xBE, 0xEF};
    memcpy(f.payload, body, 4);

    uint8_t wire[MAX_WIRE_LEN];
    size_t n = wireEncode(9, f, wire, sizeof(wire));
    TEST_ASSERT_EQUAL_UINT32(LINK_HDR + HEADER_LEN + 4, n);

    Frame got;
    uint8_t linkSrc = 0;
    TEST_ASSERT_TRUE(wireDecode(wire, n, got, &linkSrc));
    TEST_ASSERT_EQUAL_UINT32(9, linkSrc);
    TEST_ASSERT_EQUAL_UINT32(3, got.srcId);
    TEST_ASSERT_EQUAL_UINT32(1, got.destId);
    TEST_ASSERT_EQUAL_UINT32(4242, got.seq);
    TEST_ASSERT_EQUAL_UINT32(2, got.ttl);
    TEST_ASSERT_EQUAL_UINT8_ARRAY(body, got.payload, 4);
}

// The link source is the node that put the packet on the air; the frame's
// srcId is whoever originated it. Relaying is the whole reason they differ,
// and conflating them would make a two-hop mesh look like a one-hop one.
void test_link_source_is_independent_of_the_frame_source() {
    Frame f;
    f.msgType = MsgType::SOS;
    f.srcId = 4; // originated four hops away
    f.destId = 1;
    f.seq = 1;
    f.ttl = 1;
    f.payloadLen = 0;

    uint8_t wire[MAX_WIRE_LEN];
    size_t n = wireEncode(2, f, wire, sizeof(wire)); // relayed by node 2

    Frame got;
    uint8_t linkSrc = 0;
    TEST_ASSERT_TRUE(wireDecode(wire, n, got, &linkSrc));
    TEST_ASSERT_EQUAL_UINT32(2, linkSrc);
    TEST_ASSERT_EQUAL_UINT32(4, got.srcId);
}

void test_wire_encode_refuses_a_buffer_that_is_too_small() {
    Frame f;
    f.msgType = MsgType::POLL;
    f.srcId = 1;
    f.destId = BROADCAST_ID;
    f.seq = 1;
    f.ttl = 1;
    f.payloadLen = 0;
    uint8_t tiny[4];
    TEST_ASSERT_EQUAL_UINT32(0, wireEncode(1, f, tiny, sizeof(tiny)));
    TEST_ASSERT_EQUAL_UINT32(0, wireEncode(1, f, nullptr, 64));
}

void test_runt_and_oversized_packets_are_rejected() {
    uint8_t wire[MAX_WIRE_LEN + 4] = {0};
    Frame got;
    TEST_ASSERT_FALSE(wireDecode(wire, 0, got, nullptr));
    TEST_ASSERT_FALSE(wireDecode(wire, LINK_HDR + HEADER_LEN - 1, got, nullptr));
    TEST_ASSERT_FALSE(wireDecode(wire, MAX_WIRE_LEN + 1, got, nullptr));
    TEST_ASSERT_FALSE(wireLengthPlausible(0));
    TEST_ASSERT_FALSE(wireLengthPlausible(MAX_WIRE_LEN + 1));
    TEST_ASSERT_TRUE(wireLengthPlausible(LINK_HDR + HEADER_LEN));
    TEST_ASSERT_TRUE(wireLengthPlausible(MAX_WIRE_LEN));
}

void test_decode_tolerates_a_null_link_source_pointer() {
    Frame f;
    f.msgType = MsgType::ACK;
    f.srcId = 1;
    f.destId = 2;
    f.seq = 7;
    f.ttl = 1;
    f.payloadLen = 0;
    uint8_t wire[MAX_WIRE_LEN];
    size_t n = wireEncode(1, f, wire, sizeof(wire));
    Frame got;
    TEST_ASSERT_TRUE(wireDecode(wire, n, got, nullptr));
    TEST_ASSERT_EQUAL_UINT32(7, got.seq);
}

// ---------------------------------------------------------------- LoRa base
// A radio with no chip behind it: counts what the real one would have sent,
// and lets the test decide what time it is.

class FakeLoraRadio : public LoraRadioBase {
public:
    FakeLoraRadio(const LoraConfig& cfg, uint16_t permille)
        : LoraRadioBase(cfg, permille) {}

    uint32_t clockMs = 0;
    uint32_t phySends = 0;
    bool phyWorks = true;
    uint8_t lastLen = 0;

    void advance(uint32_t ms) { clockMs += ms; }

protected:
    bool phyBegin() override { return true; }
    bool phySend(const uint8_t*, uint8_t len) override {
        if (!phyWorks) return false;
        phySends++;
        lastLen = len;
        return true;
    }
    uint32_t nowMs() const override { return clockMs; }
};

void test_airtime_matches_the_calculator() {
    FakeLoraRadio r(LORA_LONG, 1000);
    TEST_ASSERT_EQUAL_UINT32(timeOnAirUs(LORA_LONG, 27), r.airtimeUs(27));
}

void test_an_unlimited_duty_cycle_never_refuses() {
    FakeLoraRadio r(LORA_LONG, 1000); // IN865: no limit
    uint8_t wire[27] = {0};
    for (int i = 0; i < 500; ++i) TEST_ASSERT_TRUE(r.send(wire, sizeof(wire)));
    TEST_ASSERT_EQUAL_UINT32(500, r.phySends);
    TEST_ASSERT_EQUAL_UINT32(0, r.refusedCount());
}

// The test that justifies the class existing.
void test_a_one_percent_duty_cycle_eventually_refuses() {
    FakeLoraRadio r(LORA_LONG, 10); // 1%
    uint8_t wire[27] = {0};

    uint32_t ok = 0;
    while (r.send(wire, sizeof(wire))) {
        ok++;
        r.advance(100); // hammering it, deliberately
        if (ok > 1000) break;
    }
    // 36 s of budget, 412 ms a packet: it stops at about 87.
    TEST_ASSERT_TRUE(ok > 80);
    TEST_ASSERT_TRUE(ok < 95);
    TEST_ASSERT_EQUAL_UINT32(ok, r.phySends); // nothing went out after the refusal
    TEST_ASSERT_EQUAL_UINT32(1, r.refusedCount());
}

void test_budget_recovers_once_the_window_rolls_past() {
    FakeLoraRadio r(LORA_LONG, 10);
    uint8_t wire[27] = {0};
    while (r.send(wire, sizeof(wire))) r.advance(100);
    TEST_ASSERT_FALSE(r.send(wire, sizeof(wire)));

    r.advance(3600000 + 60000); // an hour and a minute later
    TEST_ASSERT_TRUE(r.send(wire, sizeof(wire)));
}

// A refused transmission must not be billed, or the budget drifts shut.
void test_a_failed_phy_send_is_not_charged() {
    FakeLoraRadio r(LORA_LONG, 10);
    uint8_t wire[27] = {0};
    r.phyWorks = false;
    TEST_ASSERT_FALSE(r.send(wire, sizeof(wire)));
    TEST_ASSERT_EQUAL_UINT32(0, r.usedAirtimeUs());
    TEST_ASSERT_EQUAL_UINT32(0, r.sentCount());
}

void test_empty_and_null_sends_are_rejected() {
    FakeLoraRadio r(LORA_LONG, 1000);
    uint8_t wire[4] = {0};
    TEST_ASSERT_FALSE(r.send(wire, 0));
    TEST_ASSERT_FALSE(r.send(nullptr, 4));
    TEST_ASSERT_EQUAL_UINT32(0, r.phySends);
}

void test_poll_round_is_reachable_through_the_radio() {
    FakeLoraRadio r(LORA_LONG, 1000);
    TEST_ASSERT_EQUAL_UINT32(pollRoundUs(LORA_LONG, 7, 6, 20),
                             r.pollRoundUs(7, 6, 20));
}

void test_snr_is_absent_rather_than_fabricated() {
    RadioRx rx;
    TEST_ASSERT_FALSE(rx.hasSnr());
    rx.snrDb = 7;
    TEST_ASSERT_TRUE(rx.hasSnr());
}

void test_link_source_of_an_empty_packet_is_not_read_out_of_bounds() {
    RadioRx rx;
    rx.len = 0;
    TEST_ASSERT_EQUAL_UINT32(0, rx.linkSrc());
}

void setUp(void) {}
void tearDown(void) {}

int main(int argc, char** argv) {
    UNITY_BEGIN();
    RUN_TEST(test_wire_round_trip_preserves_the_frame);
    RUN_TEST(test_link_source_is_independent_of_the_frame_source);
    RUN_TEST(test_wire_encode_refuses_a_buffer_that_is_too_small);
    RUN_TEST(test_runt_and_oversized_packets_are_rejected);
    RUN_TEST(test_decode_tolerates_a_null_link_source_pointer);
    RUN_TEST(test_airtime_matches_the_calculator);
    RUN_TEST(test_an_unlimited_duty_cycle_never_refuses);
    RUN_TEST(test_a_one_percent_duty_cycle_eventually_refuses);
    RUN_TEST(test_budget_recovers_once_the_window_rolls_past);
    RUN_TEST(test_a_failed_phy_send_is_not_charged);
    RUN_TEST(test_empty_and_null_sends_are_rejected);
    RUN_TEST(test_poll_round_is_reachable_through_the_radio);
    RUN_TEST(test_snr_is_absent_rather_than_fabricated);
    RUN_TEST(test_link_source_of_an_empty_packet_is_not_read_out_of_bounds);
    return UNITY_END();
}
