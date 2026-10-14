#pragma once
#include "frame.h"
#include <cstddef>

namespace mesh {

// Fixed-capacity priority queue: SOS > SOS_ACK > STATUS > ACK > POLL.
// Simple linear-scan pop — fine at this capacity, not perf-critical.
class PriorityQueue {
public:
    static constexpr size_t CAPACITY = 16;

    // When full, evicts the lowest-priority queued frame to make room for a
    // higher-priority one. Returns false only if nothing queued ranks lower.
    bool push(const Frame& frame);

    // Returns false if the queue is empty. Pops the highest-priority frame.
    bool pop(Frame& out);

    bool empty() const { return count_ == 0; }
    size_t size() const { return count_; }

private:
    static int priorityOf(MsgType t);

    Frame items_[CAPACITY];
    size_t count_ = 0;
};

} // namespace mesh
