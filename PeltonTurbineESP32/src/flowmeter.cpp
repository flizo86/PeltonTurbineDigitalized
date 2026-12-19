#include "flowmeter.h"
#include <esp_timer.h>

// --- written by the interrupt, read by readFlowRateLmin() ---
static volatile unsigned long pulseCount = 0;   // pulses since the last read
static volatile int64_t firstPulseUs = 0;       // time of the first pulse in this window
static volatile int64_t lastPulseUs = 0;        // time of the most recent accepted pulse

// --- only used inside readFlowRateLmin() ---
static int64_t refPulseUs = 0;   // last pulse of the previous window (0 = none yet)
static float lastFlow = 0.0f;

// Interrupt handler: runs on every rising edge from the flowmeter.
// Kept as a plain function in a .cpp file so the IRAM_ATTR placement is reliable.
static void IRAM_ATTR flowISR() {
    int64_t now = esp_timer_get_time();                          // microseconds, ISR-safe
    if (now - lastPulseUs < (int64_t)FLOW_MIN_PULSE_GAP_US) return;  // reject noise
    if (pulseCount == 0) firstPulseUs = now;
    pulseCount++;
    lastPulseUs = now;
}

void setupFlowmeter() {
    pinMode(FLOW_SENSOR_PIN, INPUT_PULLUP);
    attachInterrupt(digitalPinToInterrupt(FLOW_SENSOR_PIN), flowISR, RISING);
}

float readFlowRateLmin() {
    noInterrupts();
    unsigned long count = pulseCount;
    int64_t first = firstPulseUs;
    int64_t last = lastPulseUs;
    pulseCount = 0;
    interrupts();

    int64_t now = esp_timer_get_time();

    if (count > 0) {
        // Reciprocal counting: N pulse intervals took (t_end - t_start) microseconds.
        // Start from the previous window's last pulse when there is one, so no
        // time is lost between windows. Otherwise use this window's first pulse.
        double intervals = 0;
        int64_t start = 0;
        if (refPulseUs > 0) {
            intervals = (double)count;
            start = refPulseUs;
        } else if (count >= 2) {
            intervals = (double)(count - 1);
            start = first;
        }
        if (intervals > 0 && last > start) {
            double hz = intervals / ((double)(last - start) / 1e6);
            lastFlow = (float)(hz / (double)FLOW_K_HZ_PER_LMIN);
        }
        refPulseUs = last;
    } else if (last == 0 || (now - last) > (int64_t)FLOW_ZERO_AFTER_US) {
        lastFlow = 0.0f;    // no flow
        refPulseUs = 0;
    }
    // (no pulse this window but not yet timed out: keep the previous value)
    return lastFlow;
}