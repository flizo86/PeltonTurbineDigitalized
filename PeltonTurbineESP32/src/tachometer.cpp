#include "tachometer.h"

static volatile unsigned long rpmPulseCount = 0;

// FC-51 output goes LOW when it sees the mark, so count falling edges.
static void IRAM_ATTR tachISR() {
    rpmPulseCount++;
}

void setupTachometer() {
    pinMode(SPEED_SENSOR_PIN, INPUT_PULLUP);
    attachInterrupt(digitalPinToInterrupt(SPEED_SENSOR_PIN), tachISR, FALLING);
}

float readShaftRpm(unsigned long durationMs) {
    noInterrupts();
    unsigned long pulses = rpmPulseCount;
    rpmPulseCount = 0;
    interrupts();

    if (durationMs == 0) return 0.0f;

    float pulsesPerSecond = (float)pulses / ((float)durationMs / 1000.0f);
    return (pulsesPerSecond / (float)PULSES_PER_REV) * 60.0f;
}