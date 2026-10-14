#include "radio.h"

namespace mesh {

size_t wireEncode(uint8_t linkSrc, const Frame& f, uint8_t* out, size_t outCap) {
    if (out == nullptr || outCap < LINK_HDR + HEADER_LEN) return 0;
    out[0] = linkSrc;
    size_t n = f.encode(out + LINK_HDR, outCap - LINK_HDR);
    if (n == 0) return 0;
    return n + LINK_HDR;
}

bool wireDecode(const uint8_t* wire, size_t len, Frame& out, uint8_t* linkSrc) {
    if (!wireLengthPlausible(len) || wire == nullptr) return false;
    if (linkSrc) *linkSrc = wire[0];
    return Frame::decode(wire + LINK_HDR, len - LINK_HDR, out);
}

bool wireLengthPlausible(size_t len) {
    return len >= LINK_HDR + HEADER_LEN && len <= MAX_WIRE_LEN;
}

} // namespace mesh
