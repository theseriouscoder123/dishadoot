#include "airtime_budget.h"

namespace mesh {

AirtimeBudget::AirtimeBudget(uint32_t windowMs, uint16_t permille)
    : windowMs_(windowMs == 0 ? 1 : windowMs) {
    bucketMs_ = windowMs_ / BUCKETS;
    if (bucketMs_ == 0) bucketMs_ = 1;
    // windowMs * permille happens to be exactly the budget in microseconds:
    // (windowMs / 1000) * (permille / 1000) seconds, times 1e6.
    budgetUs_ = windowMs_ * (uint32_t)permille;
}

void AirtimeBudget::advanceTo(uint32_t nowMs) {
    if (!started_) {
        started_ = true;
        bucketStartMs_ = nowMs;
        return;
    }

    // Unsigned subtraction, so this stays correct across the millis() wrap at
    // ~49.7 days -- which a node left running all season will reach.
    uint32_t elapsed = nowMs - bucketStartMs_;
    if (elapsed < bucketMs_) return;

    uint32_t steps = elapsed / bucketMs_;
    if (steps >= BUCKETS) {
        // Nothing in the window survives; cheaper than clearing one at a time.
        for (size_t i = 0; i < BUCKETS; ++i) buckets_[i] = 0;
        head_ = 0;
        bucketStartMs_ = nowMs;
        return;
    }

    for (uint32_t i = 0; i < steps; ++i) {
        head_ = (head_ + 1) % BUCKETS;
        buckets_[head_] = 0;
    }
    bucketStartMs_ += steps * bucketMs_;
}

uint32_t AirtimeBudget::usedUs(uint32_t nowMs) {
    advanceTo(nowMs);
    uint32_t total = 0;
    for (size_t i = 0; i < BUCKETS; ++i) total += buckets_[i];
    return total;
}

uint32_t AirtimeBudget::remainingUs(uint32_t nowMs) {
    uint32_t used = usedUs(nowMs);
    return used >= budgetUs_ ? 0 : budgetUs_ - used;
}

bool AirtimeBudget::canTransmit(uint32_t nowMs, uint32_t airtimeUs) {
    return airtimeUs <= remainingUs(nowMs);
}

void AirtimeBudget::record(uint32_t nowMs, uint32_t airtimeUs) {
    advanceTo(nowMs);
    buckets_[head_] += airtimeUs;
}

void AirtimeBudget::reset() {
    for (size_t i = 0; i < BUCKETS; ++i) buckets_[i] = 0;
    head_ = 0;
    started_ = false;
    bucketStartMs_ = 0;
}

} // namespace mesh
