#include "frame.h"

namespace mesh {

size_t Frame::encode(uint8_t* out, size_t outCapacity) const {
    if (payloadLen > MAX_PAYLOAD_LEN) return 0;
    size_t total = HEADER_LEN + payloadLen;
    if (outCapacity < total) return 0;

    size_t i = 0;
    out[i++] = static_cast<uint8_t>(msgType);
    out[i++] = srcId;
    out[i++] = destId;
    out[i++] = static_cast<uint8_t>(seq & 0xFF);
    out[i++] = static_cast<uint8_t>((seq >> 8) & 0xFF);
    out[i++] = ttl;
    out[i++] = payloadLen;
    memcpy(out + i, payload, payloadLen);
    i += payloadLen;
    return i;
}

bool Frame::decode(const uint8_t* in, size_t inLen, Frame& out) {
    if (inLen < HEADER_LEN) return false;

    size_t i = 0;
    out.msgType = static_cast<MsgType>(in[i++]);
    out.srcId = in[i++];
    out.destId = in[i++];
    uint16_t seqLow = in[i++];
    uint16_t seqHigh = in[i++];
    out.seq = static_cast<uint16_t>(seqLow | (seqHigh << 8));
    out.ttl = in[i++];
    out.payloadLen = in[i++];

    if (out.payloadLen > MAX_PAYLOAD_LEN) return false;
    if (inLen < HEADER_LEN + out.payloadLen) return false;

    memcpy(out.payload, in + i, out.payloadLen);
    return true;
}

} // namespace mesh
