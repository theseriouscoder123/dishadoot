#pragma once
#include <cstdint>
#include <cstddef>
#include <cstring>

namespace mesh {

constexpr uint8_t BROADCAST_ID = 0xFF;
constexpr size_t MAX_PAYLOAD_LEN = 32;
constexpr size_t HEADER_LEN = 7; // msgType(1)+srcId(1)+destId(1)+seq(2)+ttl(1)+payloadLen(1)
constexpr size_t MAX_FRAME_LEN = HEADER_LEN + MAX_PAYLOAD_LEN;

enum class MsgType : uint8_t {
    POLL    = 0x01,
    STATUS  = 0x02,
    ACK     = 0x03,
    SOS     = 0x04,
    SOS_ACK = 0x05,
    // 0x06-0x08 reserved for Layer 2 (BEACON, BEACON_SOS, RSSI_REPORT).
    CONFIG  = 0x09,
};

// CONFIG payload: [subtype:1][...]. Sent by the Guide to set up a trek.
enum class ConfigType : uint8_t {
    SET_TRAIL = 0x01, // [trailIndex:1], broadcast
    SET_DRIFT = 0x02, // [driftMeters:int16 LE], unicast to one node (demo control)
    SET_SPEED = 0x03, // [tenthsOfMetrePerSec:1], broadcast or unicast (demo control)

    // Trail distribution, see trail_codec.h. The Guide repeats BEGIN and every
    // CHUNK in a carousel until each node's STATUS reports the trail's id.
    TRAIL_BEGIN = 0x04, // [id:u32][count:u16][originLat7:i32][originLon7:i32]
    TRAIL_CHUNK = 0x05, // [id:u32][start:u16][n:u8] then n * [x:i16][y:i16]

    // A person, not a radio, has read the SOS. The node shows its own hiker a
    // distinct light and buzzer pattern: being heard is worth knowing.
    HELP_COMING = 0x06, // [1 = help is on the way, 0 = withdrawn], unicast
};

// SET_TRAIL index meaning "the trail uploaded from the phone", as opposed to
// one compiled into trails.h.
constexpr uint8_t UPLOADED_TRAIL_INDEX = 0xFE;

struct Frame {
    MsgType msgType;
    uint8_t srcId;
    uint8_t destId;
    uint16_t seq;
    uint8_t ttl;
    uint8_t payloadLen;
    uint8_t payload[MAX_PAYLOAD_LEN];

    // Returns bytes written, or 0 on failure (payload too large / buffer too small).
    size_t encode(uint8_t* out, size_t outCapacity) const;

    // Returns true on success, false if buffer is malformed or too short.
    static bool decode(const uint8_t* in, size_t inLen, Frame& out);
};

} // namespace mesh
