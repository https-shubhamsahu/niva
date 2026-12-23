// PR #8 review M2: an insole that has not been tared streams all-zero frames
// marked "calibrating" or "uncalibrated". The dashboard must not process or
// store them as zero-load readings.
//
// Run from the repository root (Node 22.18 or newer runs .ts directly; this
// file is outside src/, so the build does not see it):
//   node --test "startup/niva web/tests/esp32Telemetry.test.ts"
// The frame strings below are what the firmware's own nivaBuildFrame()
// produced on 24 Nov 2026 (startup/niva arduino/niva_protected_steps/niva_frame.h).

import assert from 'node:assert/strict';
import { test } from 'node:test';

import { frameValidity, isMeasurementFrame } from '../src/utils/esp32Telemetry.ts';

const UNCALIBRATED =
  '{"deviceTimestampMs":123456,"heel":0,"inner":0,"outer":0,"toe":0,"piezo":0,"impact":0,"pitch":0,"roll":0,"accZ":0,"validity":"uncalibrated","sampleHz":100,"imuClipped":false,"contact":0,"events":[],"eventsDropped":0}';
const CALIBRATING =
  '{"deviceTimestampMs":123456,"heel":0,"inner":0,"outer":0,"toe":0,"piezo":0,"impact":0,"pitch":0,"roll":0,"accZ":0,"validity":"calibrating","sampleHz":100,"imuClipped":false,"contact":0,"events":[],"eventsDropped":0}';
const VALID =
  '{"deviceTimestampMs":123456,"heel":812.50,"inner":40.25,"outer":0.00,"toe":133.00,"piezo":12.00,"impact":12.00,"pitch":3.50,"roll":-1.25,"accZ":9.81,"validity":"valid","sampleHz":100,"imuClipped":false,"contact":5,"events":[],"eventsDropped":0}';

const parse = (text: string) => JSON.parse(text) as Record<string, unknown>;

test('a frame the firmware calls valid is a measurement', () => {
  assert.equal(isMeasurementFrame(parse(VALID)), true);
  assert.equal(frameValidity(parse(VALID)), 'valid');
});

test('uncalibrated and calibrating frames are not measurements', () => {
  assert.equal(isMeasurementFrame(parse(UNCALIBRATED)), false);
  assert.equal(isMeasurementFrame(parse(CALIBRATING)), false);
  assert.equal(frameValidity(parse(UNCALIBRATED)), 'uncalibrated');
  assert.equal(frameValidity(parse(CALIBRATING)), 'calibrating');
});

test('a frame without validity (firmware before 3 Nov) is a measurement', () => {
  const legacy = { heel: 10, inner: 5, outer: 3, toe: 2 };
  assert.equal(isMeasurementFrame(legacy), true);
  assert.equal(frameValidity(legacy), '');
  assert.equal(isMeasurementFrame({ ...legacy, validity: null }), true);
});

test('a validity this app does not know is not a measurement', () => {
  assert.equal(isMeasurementFrame({ heel: 1, validity: 'something-new' }), false);
  assert.equal(isMeasurementFrame({ heel: 1, validity: 1 }), false);
  assert.equal(isMeasurementFrame({ heel: 1, validity: '' }), false);
  assert.equal(frameValidity({ heel: 1, validity: 1 }), 'unknown');
  assert.equal(frameValidity({ heel: 1, validity: '' }), 'unknown');
});
