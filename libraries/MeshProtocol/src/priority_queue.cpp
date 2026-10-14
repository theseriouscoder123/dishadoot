#include "priority_queue.h"

namespace mesh {

int PriorityQueue::priorityOf(MsgType t) {
    switch (t) {
        case MsgType::SOS:     return 0; // highest
        case MsgType::SOS_ACK: return 1;
        case MsgType::STATUS:  return 2;
        case MsgType::ACK:     return 3;
        case MsgType::CONFIG:  return 4;
        case MsgType::POLL:    return 5; // lowest
        default:               return 6;
    }
}

bool PriorityQueue::push(const Frame& frame) {
    if (count_ < CAPACITY) {
        items_[count_++] = frame;
        return true;
    }

    // Full: evict the lowest-priority frame rather than rejecting the new one,
    // so a backlog of routine traffic can never block an SOS.
    size_t worstIdx = 0;
    int worstPriority = priorityOf(items_[0].msgType);
    for (size_t i = 1; i < count_; ++i) {
        int p = priorityOf(items_[i].msgType);
        if (p > worstPriority) {
            worstPriority = p;
            worstIdx = i;
        }
    }

    if (priorityOf(frame.msgType) >= worstPriority) return false;

    items_[worstIdx] = frame;
    return true;
}

bool PriorityQueue::pop(Frame& out) {
    if (count_ == 0) return false;

    size_t bestIdx = 0;
    int bestPriority = priorityOf(items_[0].msgType);
    for (size_t i = 1; i < count_; ++i) {
        int p = priorityOf(items_[i].msgType);
        if (p < bestPriority) {
            bestPriority = p;
            bestIdx = i;
        }
    }

    out = items_[bestIdx];
    for (size_t i = bestIdx; i + 1 < count_; ++i) {
        items_[i] = items_[i + 1];
    }
    count_--;
    return true;
}

} // namespace mesh
