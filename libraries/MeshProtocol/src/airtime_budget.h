#pragma once
#include <stdint.h>
#include <stddef.h>

// Keeps a rolling account of how much airtime this node has used, so a node
// can be asked "may I send this?" before it transmits.
//
// Two separate reasons to care, and this class serves both:
//
//  1. Regulation. How much applies depends on the band, and that is not
//     settled for this project. EU868 imposes 1% per sub-band. The LoRa
//     Alliance IN865 regional parameters impose no duty-cycle limit at all.
//     India's 433 MHz delicensing is narrowband and reportedly 10%, which this
//     project's own notes flag as unverified against the GSR 698(E) text. So
//     the limit is a constructor argument, not a constant, and the default is
//     deliberately conservative.
//
//  2. Ourselves. Even where the law is silent, a mesh where every node may
//     transmit whenever it likes is a mesh that collides with itself and
//     flattens its battery. A self-imposed ceiling is worth having regardless.
//
// Accounting is bucketed rather than per-packet: a fixed ring of time buckets
// costs a few hundred bytes whatever the traffic, where a list of individual
// transmissions would grow with it.

namespace mesh {

class AirtimeBudget {
public:
    // Resolution of the rolling window. 60 buckets over an hour means the
    // window ages out in one-minute steps, which is far finer than any
    // decision made from it.
    static constexpr size_t BUCKETS = 60;

    // `permille` is parts per thousand: 10 = 1%, 100 = 10%.
    explicit AirtimeBudget(uint32_t windowMs = 3600000, uint16_t permille = 10);

    // Total airtime this node may use per window.
    uint32_t budgetUs() const { return budgetUs_; }

    // Airtime used within the window ending now.
    uint32_t usedUs(uint32_t nowMs);
    uint32_t remainingUs(uint32_t nowMs);

    // Would sending a packet of this airtime stay inside the budget?
    bool canTransmit(uint32_t nowMs, uint32_t airtimeUs);

    // Book a transmission. Call this when the packet actually goes out.
    void record(uint32_t nowMs, uint32_t airtimeUs);

    void reset();

private:
    void advanceTo(uint32_t nowMs);

    uint32_t windowMs_;
    uint32_t bucketMs_;
    uint32_t budgetUs_;
    uint32_t bucketStartMs_ = 0; // start of the newest bucket
    size_t head_ = 0;            // index of the newest bucket
    bool started_ = false;
    uint32_t buckets_[BUCKETS] = {0};
};

} // namespace mesh
