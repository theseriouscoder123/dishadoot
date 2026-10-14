#include "radio_espnow.h"

#if defined(ESP32) || defined(ARDUINO_ARCH_ESP32)

#include <Arduino.h>
#include <WiFi.h>
#include <esp_wifi.h>
#include <string.h>

namespace mesh {

namespace {
const uint8_t BROADCAST_MAC[6] = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};
}

EspNowRadio* EspNowRadio::active_ = nullptr;

bool EspNowRadio::begin(RadioRxHandler onRx) {
    onRx_ = onRx;
    active_ = this;

    // Same order that has always worked on these boards. On the Guide this
    // runs after BLE is up, deliberately.
    WiFi.mode(WIFI_STA);
    WiFi.disconnect();
    esp_wifi_set_channel(channel_, WIFI_SECOND_CHAN_NONE);

    if (esp_now_init() != ESP_OK) return false;
    esp_now_register_recv_cb(onRecvTrampoline);

    esp_now_peer_info_t peer = {};
    memcpy(peer.peer_addr, BROADCAST_MAC, 6);
    peer.channel = channel_;
    peer.ifidx = WIFI_IF_STA;
    peer.encrypt = false;
    return esp_now_add_peer(&peer) == ESP_OK;
}

void EspNowRadio::onRecvTrampoline(const esp_now_recv_info_t* info,
                                   const uint8_t* data, int len) {
    EspNowRadio* self = active_;
    if (self == nullptr || self->onRx_ == nullptr) return;
    if (len < 0 || !wireLengthPlausible((size_t)len)) return;

    RadioRx rx;
    memcpy(rx.data, data, (size_t)len);
    rx.len = (uint8_t)len;
    rx.rssiDbm = (info && info->rx_ctrl) ? info->rx_ctrl->rssi : 0;
    rx.snrDb = RadioRx::SNR_NONE; // ESP-NOW does not report one
    self->onRx_(rx);
}

bool EspNowRadio::send(const uint8_t* wire, uint8_t len) {
    if (wire == nullptr || len == 0) return false;
    return esp_now_send(BROADCAST_MAC, wire, len) == ESP_OK;
}

bool EspNowRadio::sendFrame(const Frame& f) {
    uint8_t wire[MAX_WIRE_LEN];
    size_t n = wireEncode(linkId_, f, wire, sizeof(wire));
    if (n == 0) return false;
    return send(wire, (uint8_t)n);
}

uint32_t EspNowRadio::airtimeUs(uint8_t len) const {
    (void)len;
    return 1000;
}

} // namespace mesh

#endif // ESP32
