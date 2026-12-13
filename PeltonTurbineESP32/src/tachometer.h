#ifndef TACHOMETER_H
#define TACHOMETER_H

#include <Arduino.h>

// Assigned to your fresh, safe left-side track
const int SPEED_SENSOR_PIN = 32;
extern volatile unsigned long rpmPulseCount;

// New speed ISR: FC-51 pulls signal line LOW on detection drop
inline void IRAM_ATTR registryRpmPulse() {
    rpmPulseCount++;
}

// Initializes your new physical FC-51 hardware asset
inline void setupTachometer() {
    pinMode(SPEED_SENSOR_PIN, INPUT_PULLUP);
    attachInterrupt(digitalPinToInterrupt(SPEED_SENSOR_PIN), registryRpmPulse, FALLING);
}

#endif
