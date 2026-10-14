#pragma once
#include <stdint.h>
#include <stddef.h>

#include "frame.h"

// The link layer, and the seam the mesh talks to instead of a specific radio.
//
// Until now both sketches called esp_now_send() directly and pasted the same
// twenty lines of framing into each other. That was fine while ESP-NOW was the
// only transport, but it welds the protocol to it: swapping in LoRa would mean
// editing every send site in two 1000+ line files, twice, and finding out it
// was wrong only after flashing.
//
// So: one interface, one copy of the framing, and the radio becomes a thing
// that can be substituted -- including by a fake, which is how the duty-cycle
// logic below gets tested without owning a radio at all.

namespace mesh {

// Every packet carries one byte in front of the frame: the id of the node that
// actually put it on the air. That is not the same as the frame's srcId -- a
// relayed frame keeps its original source but gets a new link source, which is
// how a node knows who it can hear directly.
constexpr size_t LINK_HDR = 1;
constexpr size_t MAX_WIRE_LEN = LINK_HDR + MAX_FRAME_LEN;

// Signal quality of a received packet.
struct RadioRx {
    uint8_t data[MAX_WIRE_LEN] = {0}; // link header followed by the frame
    uint8_t len = 0;
    int16_t rssiDbm = 0;

    // LoRa reports signal-to-noise; ESP-NOW has no equivalent, so it reports
    // SNR_NONE rather than a plausible-looking zero. Layer 2's RSSI
    // multilateration will want both, and a fabricated SNR would poison it.
    static constexpr int8_t SNR_NONE = -128;
    int8_t snrDb = SNR_NONE;

    bool hasSnr() const { return snrDb != SNR_NONE; }

    // The node that transmitted this packet, as opposed to the node that
    // originated the frame inside it.
    uint8_t linkSrc() const { return len >= LINK_HDR ? data[0] : 0; }
};

typedef void (*RadioRxHandler)(const RadioRx& rx);

class IRadio {
public:
    virtual ~IRadio() {}

    // Bring the radio up. `onRx` is called for every well-formed packet, and
    // may run in interrupt context -- keep it to a queue push.
    virtual bool begin(RadioRxHandler onRx) = 0;

    // Broadcast `len` bytes. Already-framed wire bytes, link header included.
    virtual bool send(const uint8_t* wire, uint8_t len) = 0;

    // How long this many bytes will occupy the air. Milliseconds-ish on
    // ESP-NOW, seconds on LoRa -- the whole reason scheduling has to ask.
    virtual uint32_t airtimeUs(uint8_t len) const = 0;

    // Pumps a polled radio. A no-op where reception is interrupt-driven.
    virtual void loop() {}

    // For logs and the `cfg` command, so it is never a mystery which radio a
    // board is actually running.
    virtual const char* name() const = 0;
};

// ---------------------------------------------------------------- framing
// One copy, shared by both node types and by the tests.

// Writes [linkSrc][frame...] into `out`. Returns bytes written, 0 on failure.
size_t wireEncode(uint8_t linkSrc, const Frame& f, uint8_t* out, size_t outCap);

// Reads a packet back. `linkSrc` may be null if the caller does not care.
bool wireDecode(const uint8_t* wire, size_t len, Frame& out, uint8_t* linkSrc);

// Is this packet long enough to be worth decoding at all? Cheap enough to run
// in the receive interrupt, before anything is copied.
bool wireLengthPlausible(size_t len);

} // namespace mesh
