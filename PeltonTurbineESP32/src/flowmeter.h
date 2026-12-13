#ifndef FLOWMETER_H
#define FLOWMETER_H

#include <Arduino.h>

// Plucked directly from your working baseline code
const int FLOW_SENSOR_PIN = 33;
extern volatile unsigned long pulseCount;

// Your exact working ISR function
inline void IRAM_ATTR registryPulse() {
    pulseCount++;
}

// Moves initialization tasks out of main setup
inline void setupFlowmeter() {
    pinMode(FLOW_SENSOR_PIN, INPUT_PULLUP);
    attachInterrupt(digitalPinToInterrupt(FLOW_SENSOR_PIN), registryPulse, RISING);
}

#endif
