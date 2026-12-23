// ps_portal.h - the password of the lab-mode setup portal. Pure C++, so
// tests/ps_logic_test.cpp runs it on a PC.
//
// The insole's lab mode used to open its Wi-Fi setup portal with a password
// copied from the old Wi-Fi sketch and committed to a public repository
// (PR #8 review, M1). Each device now makes its own on first use, keeps it in
// NVS and prints it on USB serial. It is never in the source, in a BLE
// characteristic, in a WebSocket frame or in the telemetry.

#ifndef PS_PORTAL_H
#define PS_PORTAL_H

#include <stddef.h>
#include <stdint.h>
#include <string.h>

// WPA2 needs 8 to 63 characters; WiFiManager refuses to start the portal
// outside that range (an empty password would leave the access point open,
// so a password that is not valid must never be passed on).
static const size_t PS_PORTAL_PASS_LEN = 12;

// 31 characters, without 0 O 1 I L, so the password can be read off a serial
// monitor and typed on a phone. 31^12 is about 2^59.
static const char PS_PORTAL_ALPHABET[] = "23456789ABCDEFGHJKMNPQRSTUVWXYZ";

// `rnd` returns 32 random bits per call (esp_random() on the device, with the
// radio on). Writes PS_PORTAL_PASS_LEN characters and a terminator.
inline bool psMakePortalPassword(uint32_t (*rnd)(), char* out, size_t cap) {
  if (rnd == nullptr || out == nullptr || cap < PS_PORTAL_PASS_LEN + 1) return false;
  const uint32_t n = (uint32_t)(sizeof(PS_PORTAL_ALPHABET) - 1);
  for (size_t i = 0; i < PS_PORTAL_PASS_LEN; ++i) out[i] = PS_PORTAL_ALPHABET[rnd() % n];
  out[PS_PORTAL_PASS_LEN] = '\0';
  return true;
}

// True for a password this firmware made: the right length and only
// characters from the alphabet. Anything else found in NVS is replaced.
inline bool psPortalPasswordValid(const char* p) {
  if (p == nullptr || strlen(p) != PS_PORTAL_PASS_LEN) return false;
  for (size_t i = 0; i < PS_PORTAL_PASS_LEN; ++i) {
    if (strchr(PS_PORTAL_ALPHABET, p[i]) == nullptr) return false;
  }
  return true;
}

#endif  // PS_PORTAL_H
