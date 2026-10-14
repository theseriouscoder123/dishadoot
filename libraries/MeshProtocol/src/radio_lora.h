#pragma once
#include <stdint.h>

#include "radio.h"
#include "lora_airtime.h"
#include "airtime_budget.h"

// Everything about a LoRa radio that is not the chip.
//
// The chip is not chosen yet -- the project owns four unsolderable E220s and is
// leaning towards an Ra-06 without that being settled -- so writing a driver
// now would be writing against a guess. What can be written now, and tested
// now, is the half that is the same whichever part arrives: how long a packet
// takes, how much airtime has been spent, and whether this node is allowed to
// transmit at all.
//
// That half is here. The chip-specific half is two methods a subclass fills in
// once the module is on the bench. A test subclass fills them in with counters
// instead, which is how the duty-cycle logic is verified without a radio.

namespace mesh {

class LoraRadioBase : public IRadio {
public:
    // `dutyPermille` is parts per thousand; 1000 means "no limit", which is
    // what the LoRa Alliance IN865 plan says. See AirtimeBudget for why this
    // is a parameter rather than a constant.
    LoraRadioBase(const LoraConfig& cfg, uint16_t dutyPermille = 1000,
                  uint32_t windowMs = 3600000)
        : cfg_(cfg), budget_(windowMs, dutyPermille),
          unlimited_(dutyPermille >= 1000) {}

    bool begin(RadioRxHandler onRx) override {
        onRx_ = onRx;
        return phyBegin();
    }

    // Refuses rather than transmits when the budget is spent. Refusing is the
    // honest failure: a radio that transmits anyway is one that gets the
    // project in trouble, and a caller that is told "no" can retry later.
    bool send(const uint8_t* wire, uint8_t len) override {
        if (wire == nullptr || len == 0) return false;
        const uint32_t air = airtimeUs(len);
        const uint32_t now = nowMs();
        if (!unlimited_ && !budget_.canTransmit(now, air)) {
            refusals_++;
            return false;
        }
        if (!phySend(wire, len)) return false;
        budget_.record(now, air);
        sent_++;
        sentAirtimeUs_ += air;
        return true;
    }

    uint32_t airtimeUs(uint8_t len) const override {
        return timeOnAirUs(cfg_, len);
    }

    const char* name() const override { return "LoRa"; }

    // --- what the scheduler above wants to know -----------------------------
    const LoraConfig& config() const { return cfg_; }
    uint32_t usedAirtimeUs() { return budget_.usedUs(nowMs()); }
    uint32_t remainingAirtimeUs() { return budget_.remainingUs(nowMs()); }
    uint32_t sentCount() const { return sent_; }
    uint32_t refusedCount() const { return refusals_; }
    uint64_t totalAirtimeUs() const { return sentAirtimeUs_; }

    // Cost of a full poll round at this setting, so the Guide can refuse a
    // poll interval the radio cannot honour instead of silently missing polls.
    uint32_t pollRoundUs(uint8_t nodeCount, uint8_t pollPayload,
                         uint8_t statusPayload) const {
        return mesh::pollRoundUs(cfg_, nodeCount, pollPayload, statusPayload);
    }

protected:
    // --- the chip-specific half, filled in when a module is chosen ----------
    virtual bool phyBegin() = 0;
    virtual bool phySend(const uint8_t* wire, uint8_t len) = 0;

    // Overridable so tests can drive time instead of waiting for it.
    virtual uint32_t nowMs() const = 0;

    // A driver calls this from its receive path.
    void deliver(const RadioRx& rx) {
        if (onRx_) onRx_(rx);
    }

    LoraConfig cfg_;
    AirtimeBudget budget_;
    bool unlimited_;
    RadioRxHandler onRx_ = nullptr;
    uint32_t sent_ = 0;
    uint32_t refusals_ = 0;
    uint64_t sentAirtimeUs_ = 0;
};

} // namespace mesh
