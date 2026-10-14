#include "dedup.h"

namespace mesh {

void DedupCache::prune(uint32_t nowMs) {
    for (auto& e : entries_) {
        if (e.valid && (nowMs - e.timestampMs) > windowMs_) {
            e.valid = false;
        }
    }
}

bool DedupCache::isDuplicate(uint8_t srcId, uint16_t seq, uint32_t nowMs) {
    prune(nowMs);

    for (auto& e : entries_) {
        if (e.valid && e.srcId == srcId && e.seq == seq) {
            return true;
        }
    }

    entries_[nextSlot_] = Entry{srcId, seq, nowMs, true};
    nextSlot_ = (nextSlot_ + 1) % CAPACITY;
    return false;
}

} // namespace mesh
