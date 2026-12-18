#include "flowmeter.h"

// Only this file touches the counter, so it can stay private (static).
static volatile unsigned long pulseCount = 0;

// Interrupt handler: runs on every rising edge from the flowmeter.
// Kept as a plain function in a .cpp file (not inline in a header) so the
// IRAM_ATTR placement is reliable.
static void IRAM_ATTR flowISR() {
    pulseCount = pulseCount + 1;
}

void setupFlowmeter() {
    pinMode(FLOW_SENSOR_PIN, INPUT_PULLUP);
    attachInterrupt(digitalPinToInterrupt(FLOW_SENSOR_PIN), flowISR, RISING);
}

float readFlowRateLmin(unsigned long durationMs) {
    // Grab and reset the counter without the interrupt changing it half-way.
    noInterrupts();
    unsigned long pulses = pulseCount;
    pulseCount = 0;
    interrupts();

    if (durationMs == 0) return 0.0f;

    // FS400A: pulse frequency (Hz) = 4.8 * Q (L/min)
    float frequencyHz = (float)pulses / ((float)durationMs / 1000.0f);
    return frequencyHz / 4.8f;
}