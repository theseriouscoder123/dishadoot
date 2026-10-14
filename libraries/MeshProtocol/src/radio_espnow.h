#pragma once
#include "radio.h"

// ESP-NOW standing in for a LoRa radio, behind the same interface the real one
// will use. This is the transport both node types have always run on; the only
// thing that has changed is that it is now one implementation of something
// rather than the only thing there is.
//
// ESP32-only by construction, so the whole file disappears on a native build
// and the pure parts of the protocol stay unit-testable off-target.

#if defined(ESP32) || defined(ARDUINO_ARCH_ESP32)

#include <esp_now.h>

namespace mesh {

class EspNowRadio : public IRadio {
public:
    // `linkId` is this node's id, written into the link header of everything
    // it transmits. The Guide passes GUIDE_ID; a trail node passes its own,
    // which is why it is settable after construction -- the id is read from
    // flash, and may be changed over serial, after the radio object exists.
    EspNowRadio(uint8_t linkId, uint8_t wifiChannel)
        : linkId_(linkId), channel_(wifiChannel) {}

    void setLinkId(uint8_t id) { linkId_ = id; }
    uint8_t linkId() const { return linkId_; }

    bool begin(RadioRxHandler onRx) override;
    bool send(const uint8_t* wire, uint8_t len) override;

    // ESP-NOW rides a 1 Mbit/s management frame, so a packet is gone in about
    // a millisecond whatever its length. Reported as a flat estimate rather
    // than a computed value, because pretending to know it precisely would
    // make the LoRa comparison look more alike than it is.
    uint32_t airtimeUs(uint8_t len) const override;

    const char* name() const override { return "ESP-NOW"; }

    // Convenience for the common case: frame a Frame and put it on the air.
    bool sendFrame(const Frame& f);

private:
    // ESP-NOW's receive callback is a plain C function pointer with no user
    // data, so the active radio has to be reachable from a static.
    static void onRecvTrampoline(const esp_now_recv_info_t* info,
                                 const uint8_t* data, int len);
    static EspNowRadio* active_;

    uint8_t linkId_;
    uint8_t channel_;
    RadioRxHandler onRx_ = nullptr;
};

} // namespace mesh

#endif // ESP32
