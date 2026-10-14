#pragma once
#include <cstdint>
#include <cstddef>

namespace mesh {

// Rolling (srcId, seq) cache. Call isDuplicate() on every received frame
// before relaying it — protects against re-flooding packets you've already
// seen and relayed within the window.
class DedupCache {
public:
    explicit DedupCache(uint32_t windowMs = 60000) : windowMs_(windowMs) {}

    // Returns true if this (srcId, seq) was already seen within the window.
    // If not a duplicate, records it as seen at nowMs.
    bool isDuplicate(uint8_t srcId, uint16_t seq, uint32_t nowMs);

private:
    static constexpr size_t CAPACITY = 32;

    struct Entry {
        uint8_t srcId = 0;
        uint16_t seq = 0;
        uint32_t timestampMs = 0;
        bool valid = false;
    };

    Entry entries_[CAPACITY];
    size_t nextSlot_ = 0;
    uint32_t windowMs_;

    void prune(uint32_t nowMs);
};

} // namespace mesh
