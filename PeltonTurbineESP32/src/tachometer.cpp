#include "tachometer.h"
#include <esp_timer.h>

// Ring buffer of the most recent pulse times (power of 2, must be > PULSES_PER_REV).
constexpr uint32_t RING_N = 16;
static_assert(PULSES_PER_REV >= 1 && PULSES_PER_REV < (int)RING_N,
              "PULSES_PER_REV must be between 1 and 15");

// --- written by the interrupt, read by readShaftRpm() ---
static volatile int64_t ringUs[RING_N];       // times of the last accepted pulses
static volatile uint32_t pulseIndex = 0;      // number of accepted pulses so far
static volatile int64_t lastPulseUs = 0;      // time of the most recent accepted pulse
static volatile unsigned long windowPulses = 0;  // pulses since the last read (debug)
static volatile int64_t revTimeSumUs = 0;     // sum of "time for one full revolution"
static volatile unsigned long revTimeCount = 0;

static float lastRpm = 0.0f;

// Falling edge = the IR module saw the mark (its output goes LOW).
//
// Each pulse measures the time of ONE WHOLE REVOLUTION: now minus the pulse
// PULSES_PER_REV pulses ago. Because every measurement spans exactly one full
// turn, marks that are not perfectly evenly spaced (or a mark that triggers
// twice) cancel out, and the result no longer depends on how many pulses
// happen to fall inside the reporting window.
static void IRAM_ATTR tachISR() {
    int64_t now = esp_timer_get_time();                       // microseconds, ISR-safe
    if (now - lastPulseUs < (int64_t)MIN_PULSE_GAP_US) return;  // reject chatter
    lastPulseUs = now;

    uint32_t n = pulseIndex;
    ringUs[n % RING_N] = now;
    pulseIndex = n + 1;
    windowPulses = windowPulses + 1;

    if (n >= (uint32_t)PULSES_PER_REV) {
        int64_t oneRevAgo = ringUs[(n - PULSES_PER_REV) % RING_N];
        revTimeSumUs = revTimeSumUs + (now - oneRevAgo);
        revTimeCount = revTimeCount + 1;
    }
}

void setupTachometer() {
    pinMode(SPEED_SENSOR_PIN, INPUT_PULLUP);
    attachInterrupt(digitalPinToInterrupt(SPEED_SENSOR_PIN), tachISR, FALLING);
}

float readShaftRpm(unsigned long* pulsesInWindow) {
    noInterrupts();
    unsigned long pulses = windowPulses;
    unsigned long revs = revTimeCount;
    int64_t sum = revTimeSumUs;
    int64_t last = lastPulseUs;
    windowPulses = 0;
    revTimeCount = 0;
    revTimeSumUs = 0;
    interrupts();

    if (pulsesInWindow) *pulsesInWindow = pulses;
    int64_t now = esp_timer_get_time();

    if (revs > 0) {
        double avgRevSeconds = ((double)sum / (double)revs) / 1e6;   // average time of one turn
        lastRpm = (float)(60.0 / avgRevSeconds);
    } else if (last == 0 || (now - last) > (int64_t)ZERO_AFTER_US) {
        lastRpm = 0.0f;     // stopped
    }
    // (no new turn measured but not yet timed out: keep the previous value)
    return lastRpm;
}