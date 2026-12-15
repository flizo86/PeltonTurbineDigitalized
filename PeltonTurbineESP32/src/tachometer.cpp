#include "tachometer.h"
#include <esp_timer.h>

// --- written by the interrupt, read by readShaftRpm() ---
static volatile unsigned long pulseCount = 0;   // pulses since the last read
static volatile int64_t firstPulseUs = 0;       // time of the first pulse in this window
static volatile int64_t lastPulseUs = 0;        // time of the most recent accepted pulse

// --- only used inside readShaftRpm() ---
static int64_t refPulseUs = 0;   // last pulse of the previous window (0 = none yet)
static float lastRpm = 0.0f;

// Falling edge = the TCRT5000 module saw the mark (its output goes LOW).
static void IRAM_ATTR tachISR() {
    int64_t now = esp_timer_get_time();            // microseconds, safe inside an ISR
    if (now - lastPulseUs >= (int64_t)MIN_PULSE_GAP_US) {   // reject chatter
        if (pulseCount == 0) firstPulseUs = now;
        pulseCount++;
        lastPulseUs = now;
    }
}

void setupTachometer() {
    pinMode(SPEED_SENSOR_PIN, INPUT_PULLUP);
    attachInterrupt(digitalPinToInterrupt(SPEED_SENSOR_PIN), tachISR, FALLING);
}

float readShaftRpm(unsigned long* pulsesInWindow) {
    noInterrupts();
    unsigned long count = pulseCount;
    int64_t first = firstPulseUs;
    int64_t last = lastPulseUs;
    pulseCount = 0;
    interrupts();

    if (pulsesInWindow) *pulsesInWindow = count;
    int64_t now = esp_timer_get_time();

    if (count > 0) {
        // Reciprocal counting: N pulses took (t_end - t_start) microseconds.
        // Start from the previous window's last pulse when we have one, so no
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
            double seconds = (double)(last - start) / 1e6;
            lastRpm = (float)((intervals / seconds) * 60.0 / (double)PULSES_PER_REV);
        }
        refPulseUs = last;
    } else if (last == 0 || (now - last) > (int64_t)ZERO_AFTER_US) {
        lastRpm = 0.0f;     // stopped
        refPulseUs = 0;
    }
    // (count == 0 but still within the timeout: keep the previous value)
    return lastRpm;
}