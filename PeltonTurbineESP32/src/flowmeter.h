#pragma once
#include <Arduino.h>
 
// FS400A G1" flowmeter on GPIO33
constexpr int FLOW_SENSOR_PIN = 33;
 
void setupFlowmeter();
 
// Returns the flow rate in L/min averaged over the last `durationMs`
// milliseconds, then resets the pulse counter.
float readFlowRateLmin(unsigned long durationMs);
 