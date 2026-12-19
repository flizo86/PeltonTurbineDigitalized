#pragma once
#include <Arduino.h>

// FS400A G1" flowmeter on GPIO33
constexpr int FLOW_SENSOR_PIN = 33;

// FS400A: pulse frequency (Hz) = K x flow (L/min). Datasheets say 4.8.
// Your bucket test matched it. If it ever reads consistently high or low by a
// fixed ratio, adjust this number (new K = old K x reading / true flow).
constexpr float FLOW_K_HZ_PER_LMIN = 4.8f;

// Ignore edges closer together than this (microseconds): filters wiring noise.
// 500 us allows up to 2000 pulses per second, far above the FS400A maximum.
constexpr unsigned long FLOW_MIN_PULSE_GAP_US = 500;

// Report 0 L/min when no pulse has arrived for this long (microseconds).
constexpr unsigned long FLOW_ZERO_AFTER_US = 2000000;

void setupFlowmeter();

// Returns the flow rate in L/min. It measures the exact time between pulses
// (microsecond timer), so readings are not limited to whole-pulse steps per
// reporting window, however short that window is.
float readFlowRateLmin();