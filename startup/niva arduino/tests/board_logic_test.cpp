// Off-target tests for niva_protected_steps/niva_board_logic.h: MCP3208
// frames, LSM6DSO32 settings and byte order, MAX17048 conversions, the
// insole tail check and the low-battery policy.
//
// Expected values come from the vendor sources named in that header. These
// tests check the arithmetic and bit layout; they say nothing about whether
// a real board answers that way (that is bring-up).

#include <math.h>
#include <stdio.h>

#include "niva_board_logic.h"

static int failures = 0;
static int checks = 0;
#define CHECK(cond)                                                    \
  do {                                                                 \
    checks++;                                                          \
    if (!(cond)) {                                                     \
      printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond);           \
      failures++;                                                      \
    }                                                                  \
  } while (0)

static bool near(float a, float b, float tol) { return fabsf(a - b) <= tol; }

static void testMcp3208() {
  uint8_t tx[3];
  nivaMcp3208Command(0, tx);
  CHECK(tx[0] == 0x06 && tx[1] == 0x00 && tx[2] == 0x00);   // start, single-ended, D2..D0 = 000
  nivaMcp3208Command(4, tx);
  CHECK(tx[0] == 0x07 && tx[1] == 0x00);                    // D2 = 1
  nivaMcp3208Command(5, tx);
  CHECK(tx[0] == 0x07 && tx[1] == 0x40);
  nivaMcp3208Command(7, tx);
  CHECK(tx[0] == 0x07 && tx[1] == 0xC0);
  const uint8_t rx[3] = {0xFF, 0xFA, 0xBC};                 // high nibble of byte 2 is not data
  CHECK(nivaMcp3208Result(rx) == 0xABC);
  const uint8_t full[3] = {0x00, 0x0F, 0xFF};
  CHECK(nivaMcp3208Result(full) == 4095);
}

static bool isWrite(const NivaRegWrite& w, uint8_t reg, uint8_t value) { return w.reg == reg && w.value == value; }

static void testLsm6Setup() {
  NivaRegWrite w[NIVA_LSM6_SETUP_MAX];
  // LSM6DSV32X: ranges in CTRL8 and CTRL6, rates in the LOW nibble of CTRL1/2.
  CHECK(nivaLsm6IdKnown(0x70));
  CHECK(nivaLsm6Setup(NIVA_LSM6_ID_DSV32X, 500, w) == 4);
  CHECK(isWrite(w[0], 0x17, 0x06));   // +-16 g, and bit 2, which the datasheet requires
  CHECK(isWrite(w[1], 0x15, 0x02));   // 500 dps
  CHECK(isWrite(w[2], 0x10, 0x06));   // accel 120 Hz
  CHECK(isWrite(w[3], 0x11, 0x06));   // gyro 120 Hz
  CHECK(nivaLsm6Setup(NIVA_LSM6_ID_DSV32X, 2000, w) == 4 && isWrite(w[1], 0x15, 0x04));
  CHECK(nivaLsm6Ctrl1Xl(NIVA_LSM6_ID_DSV32X) == 0x00);   // the older parts' value must never reach it
  // The older parts get exactly the writes they got before.
  CHECK(nivaLsm6Setup(NIVA_LSM6_ID_DSO32, 500, w) == 2 && isWrite(w[0], 0x10, 0x4C) && isWrite(w[1], 0x11, 0x44));
  CHECK(nivaLsm6Setup(NIVA_LSM6_ID_DS3TRC, 2000, w) == 2 && isWrite(w[0], 0x10, 0x44) && isWrite(w[1], 0x11, 0x4C));
  CHECK(nivaLsm6Setup(0x00, 500, w) == 0 && nivaLsm6Setup(0xFF, 500, w) == 0);
  // I2C off: IF_CFG bit 0 on the LSM6DSV32X, CTRL4_C bit 2 on the others.
  CHECK(isWrite(nivaLsm6I2cOff(NIVA_LSM6_ID_DSV32X), 0x03, 0x01));
  CHECK(isWrite(nivaLsm6I2cOff(NIVA_LSM6_ID_DSO32), 0x13, 0x04));
  CHECK(isWrite(nivaLsm6I2cOff(NIVA_LSM6_ID_DS3TRC), 0x13, 0x04));
}

static void testLsm6() {
  CHECK(nivaLsm6Ctrl1Xl(NIVA_LSM6_ID_DSO32) == 0x4C);    // ODR 104 Hz, +-16 g on the LSM6DSO32
  CHECK(nivaLsm6Ctrl1Xl(NIVA_LSM6_ID_DS3TRC) == 0x44);   // ODR 104 Hz, +-16 g on the LSM6DS3TR-C
  // An unknown part is never given a range (nivaBoardImuBegin refuses it before
  // writing; this pins the answer anyway, so it cannot silently become +-16 g).
  CHECK(nivaLsm6Ctrl1Xl(0x00) == 0x00 && nivaLsm6Ctrl1Xl(0xFF) == 0x00 && nivaLsm6Ctrl1Xl(0x68) == 0x00);
  CHECK(nivaLsm6IdKnown(0x6C) && nivaLsm6IdKnown(0x6A));
  CHECK(!nivaLsm6IdKnown(0x00) && !nivaLsm6IdKnown(0xFF) && !nivaLsm6IdKnown(0x68));   // 0x68 is the MPU6050
  CHECK(nivaLsm6Ctrl2G(500) == 0x44);      // ODR 104 Hz, 500 dps
  CHECK(nivaLsm6Ctrl2G(2000) == 0x4C);     // ODR 104 Hz, 2000 dps
  testLsm6Setup();
  CHECK(near(NIVA_LSM6_ACCEL_LSB_PER_G, 2049.18f, 0.01f));
  CHECK(near(nivaLsm6GyroLsbPerDps(500), 57.143f, 0.001f));
  CHECK(near(nivaLsm6GyroLsbPerDps(2000), 14.286f, 0.001f));
  // gx = 0x0102, gy = -2, gz = 0x7FFF, ax = 0x1000, ay = -32768, az = 2049
  const uint8_t b[12] = {0x02, 0x01, 0xFE, 0xFF, 0xFF, 0x7F, 0x00, 0x10, 0x00, 0x80, 0x01, 0x08};
  int16_t raw[6];
  nivaLsm6Unpack(b, raw);
  CHECK(raw[0] == 0x1000 && raw[1] == -32768 && raw[2] == 2049);   // accel first, as the MPU6050 order
  CHECK(raw[3] == 0x0102 && raw[4] == -2 && raw[5] == 0x7FFF);
}

static void testGauge() {
  CHECK(nivaGaugeVcellMv(0) == 0);
  CHECK(nivaGaugeVcellMv(38400) == 3000);    // 38400 x 78.125 uV
  CHECK(nivaGaugeVcellMv(53760) == 4200);
  CHECK(nivaGaugeVcellMv(65535) == 5119);
  // Default register 0x96__ is 3.0 V; 2.68 V is code 67. Bits 8:0 survive.
  CHECK(nivaGaugeVresetWord(0x9600, 3000) == 0x9600);
  CHECK(nivaGaugeVresetWord(0x9600, NIVA_GAUGE_VRESET_MV) == (67 << 9));
  CHECK(nivaGaugeVresetWord(0x9701, NIVA_GAUGE_VRESET_MV) == ((67 << 9) | 0x0101));
  CHECK(nivaGaugeVresetWord(0x0000, 9000) == (127 << 9));   // clamped to 7 bits
}

static void testTail() {
  NivaTailResult r = nivaClassifyTail(2048, 4095);
  CHECK(r.state == NivaTail::NO_INSERT);
  r = nivaClassifyTail(2048, 1310);
  CHECK(r.state == NivaTail::OK && r.side == 'R');
  r = nivaClassifyTail(2340, 3378);
  CHECK(r.state == NivaTail::OK && r.side == 'L');
  r = nivaClassifyTail(2200, 1310 + 80);
  CHECK(r.state == NivaTail::OK && r.side == 'R');
  r = nivaClassifyTail(2200, 1310 + 81);
  CHECK(r.state == NivaTail::UNKNOWN_ID);
  r = nivaClassifyTail(2048, 2200);
  CHECK(r.state == NivaTail::UNKNOWN_ID && r.side == '?');
  r = nivaClassifyTail(2451, 1310);
  CHECK(r.state == NivaTail::FAULT);           // a shorted tail drives CH6 up, even with a good ID
  r = nivaClassifyTail(1949, 4095);
  CHECK(r.state == NivaTail::FAULT);
  r = nivaClassifyTail(4095, 4095);
  CHECK(r.state == NivaTail::FAULT);           // fault wins over "no insert"
  CHECK(nivaTailText(NivaTail::OK)[0] == 'o');
}

// The thresholds are DESIGN CHOICES in niva_board_logic.h. The first four
// checks pin behaviour any sensible policy needs; the rest pin this one.
static void testPowerPolicy() {
  NivaPowerPolicy p;
  bool any = false;
  for (int i = 0; i < 100; ++i) any = any || p.shouldShutDown(0);
  CHECK(!any);                                  // no gauge reading: never shut down

  NivaPowerPolicy full;
  any = false;
  for (int i = 0; i < 100; ++i) any = any || full.shouldShutDown(4150);
  CHECK(!any);                                  // full cell: never

  NivaPowerPolicy dip;
  const uint16_t mv[] = {3900, 3000, 3900, 3900, 3000, 3000, 3900, 3900};
  any = false;
  for (int i = 0; i < 8; ++i) any = any || dip.shouldShutDown(mv[i]);
  CHECK(!any);                                  // dips between good readings: not a flat cell

  NivaPowerPolicy flat;
  int callsToTrip = -1;
  for (int i = 0; i < 10 && callsToTrip < 0; ++i) {
    if (flat.shouldShutDown(3150)) callsToTrip = i + 1;
  }
  CHECK(callsToTrip >= 2 && callsToTrip <= 10);  // a flat cell trips within 100 s, but not on one reading
  CHECK(callsToTrip == NIVA_POWER_LOW_READINGS);

  NivaPowerPolicy edge;
  any = false;
  for (int i = 0; i < 10; ++i) any = any || edge.shouldShutDown(NIVA_POWER_LOW_MV);
  CHECK(!any);                                  // at the threshold is not below it
  NivaPowerPolicy gap;
  const uint16_t gapMv[] = {3400, 3400, 0, 3400};
  callsToTrip = -1;
  for (int i = 0; i < 4 && callsToTrip < 0; ++i) {
    if (gap.shouldShutDown(gapMv[i])) callsToTrip = i + 1;
  }
  CHECK(callsToTrip == 4);                      // a missed reading neither trips nor clears the count
  NivaPowerPolicy flicker;
  const uint16_t flickerMv[] = {3050, 3050, 3500, 3050, 3050, 3500};
  any = false;
  for (int i = 0; i < 6; ++i) any = any || flicker.shouldShutDown(flickerMv[i]);
  CHECK(!any);                                  // known gap: one good reading in three resets the count
}

// Boot check: one reading near rest, before the radios start.
static void testPowerBoot() {
  // No reading never puts the pod to sleep, whatever the reset.
  CHECK(!nivaPowerSleepAtBoot(0, false, false));
  CHECK(!nivaPowerSleepAtBoot(0, true, false));
  CHECK(!nivaPowerSleepAtBoot(0, false, true));
  // Power-on or software reset: the running threshold.
  CHECK(nivaPowerSleepAtBoot(3499, false, false));
  CHECK(!nivaPowerSleepAtBoot(NIVA_POWER_LOW_MV, false, false));
  // After a brown-out: the higher threshold, on a single reading.
  CHECK(nivaPowerSleepAtBoot(3790, true, false));
  CHECK(!nivaPowerSleepAtBoot(NIVA_POWER_LOW_MV_AFTER_BROWNOUT, true, false));
  // After a low-battery sleep: hysteresis. 3.55 V would pass the running
  // threshold but is not enough to start the radios again.
  CHECK(nivaPowerSleepAtBoot(3550, false, true));
  CHECK(!nivaPowerSleepAtBoot(NIVA_POWER_RESUME_MV, false, true));
  // A healthy cell stopped by a contact-bounce brown-out comes back on the
  // next button press.
  CHECK(nivaPowerSleepAtBoot(3790, true, false) && !nivaPowerSleepAtBoot(3790, false, true));
  CHECK(NIVA_POWER_RESUME_MV > NIVA_POWER_LOW_MV);
}

int main() {
  testMcp3208();
  testLsm6();
  testGauge();
  testTail();
  testPowerPolicy();
  testPowerBoot();
  printf("board_logic_test: %d checks, %d failed\n", checks, failures);
  return failures == 0 ? 0 : 1;
}
