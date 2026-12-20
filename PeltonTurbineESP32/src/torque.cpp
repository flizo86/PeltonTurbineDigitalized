#include "torque.h"
#include <Preferences.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static portMUX_TYPE hxMux = portMUX_INITIALIZER_UNLOCKED;
static Preferences prefs;

// Calibration (stored in flash, survives resets and re-uploads of the program)
static long offsetCounts = 0;         // raw reading at zero load
static float countsPerNewton = 0.0f;  // 0 = not calibrated yet

// Samples collected since the last readTorqueNm()
static double sampleSum = 0;
static unsigned long sampleCount = 0;
static unsigned long lastSampleMs = 0;
static bool filteredValid = false;
static float filteredForceN = 0.0f;

static void warnEvery(unsigned long periodMs, unsigned long* last, const char* text) {
    unsigned long now = millis();
    if (now - *last >= periodMs) {
        *last = now;
        Serial.println(text);
    }
}

// Reads one sample if the HX711 has one ready. Does not wait.
static bool readRaw(long* out) {
    if (digitalRead(TORQUE_DT_PIN) == HIGH) return false;   // DT low = data ready

    uint32_t value = 0;
    // Keep interrupts off while clocking: the HX711 powers down if SCK stays
    // high for more than about 60 us.
    portENTER_CRITICAL(&hxMux);
    for (int i = 0; i < 24; i++) {
        digitalWrite(TORQUE_SCK_PIN, HIGH);
        delayMicroseconds(1);
        value = (value << 1) | (uint32_t)(digitalRead(TORQUE_DT_PIN) ? 1 : 0);
        digitalWrite(TORQUE_SCK_PIN, LOW);
        delayMicroseconds(1);
    }
    // 25th pulse = next conversion uses channel A, gain 128
    digitalWrite(TORQUE_SCK_PIN, HIGH);
    delayMicroseconds(1);
    digitalWrite(TORQUE_SCK_PIN, LOW);
    delayMicroseconds(1);
    portEXIT_CRITICAL(&hxMux);

    if (value & 0x800000UL) value |= 0xFF000000UL;   // 24-bit two's complement
    *out = (long)(int32_t)value;
    return true;
}

// Blocking average of n samples (only used by the calibration commands).
static bool averageRaw(int n, unsigned long timeoutMs, double* avg) {
    double sum = 0;
    int got = 0;
    unsigned long start = millis();
    while (got < n && (millis() - start) < timeoutMs) {
        long r;
        if (readRaw(&r)) {
            sum += r;
            got++;
            lastSampleMs = millis();
        }
        delay(1);
    }
    if (got < n) return false;
    *avg = sum / got;
    return true;
}

static void resetAccumulators() {
    sampleSum = 0;
    sampleCount = 0;
    filteredValid = false;
}

void setupTorque() {
    pinMode(TORQUE_SCK_PIN, OUTPUT);
    digitalWrite(TORQUE_SCK_PIN, LOW);     // SCK low = HX711 awake
    pinMode(TORQUE_DT_PIN, INPUT);

    prefs.begin("torque", false);
    offsetCounts = prefs.getLong("offset", 0);
    countsPerNewton = prefs.getFloat("cpn", 0.0f);
    lastSampleMs = millis();

    Serial.printf("[TORQUE] arm = %.3f m (set TORQUE_ARM_M to your real value)\n", TORQUE_ARM_M);
    if (countsPerNewton == 0.0f) {
        Serial.println("[TORQUE] not calibrated: send t (zero), then c<grams> with a known weight, e.g. c500");
    } else {
        Serial.printf("[TORQUE] calibration loaded: offset %ld counts, %.2f counts/N\n", offsetCounts, countsPerNewton);
    }
}

void torquePoll() {
    long raw;
    if (readRaw(&raw)) {
        sampleSum += raw;
        sampleCount++;
        lastSampleMs = millis();
    }
}

float readTorqueNm() {
    static unsigned long lastWarnMs = 0;

    if (millis() - lastSampleMs > 2000) {
        warnEvery(5000, &lastWarnMs, "[TORQUE] no data from HX711: check VCC=3V3, GND, DT=GPIO19, SCK=GPIO18");
        resetAccumulators();
        return 0.0f;
    }
    if (countsPerNewton == 0.0f) {
        warnEvery(10000, &lastWarnMs, "[TORQUE] not calibrated: send t, then c<grams> (e.g. c500)");
        resetAccumulators();
        return 0.0f;
    }

    if (sampleCount > 0) {
        double avgRaw = sampleSum / (double)sampleCount;
        sampleSum = 0;
        sampleCount = 0;
        float forceN = TORQUE_SIGN * (float)((avgRaw - (double)offsetCounts) / (double)countsPerNewton);
        if (!filteredValid) {
            filteredForceN = forceN;
            filteredValid = true;
        } else {
            filteredForceN += TORQUE_SMOOTHING * (forceN - filteredForceN);
        }
    }
    // (no new sample since the last call: keep the previous value)
    return (filteredForceN - TORQUE_OPPOSING_FORCE_N) * TORQUE_ARM_M;
}

// ---------------------------------------------------------------- commands
static void cmdTare() {
    double avg;
    if (!averageRaw(10, 3000, &avg)) {
        Serial.println("[TORQUE] tare failed: no data from HX711");
        return;
    }
    offsetCounts = (long)llround(avg);
    prefs.putLong("offset", offsetCounts);
    resetAccumulators();
    Serial.printf("[TORQUE] zero set: offset %ld counts\n", offsetCounts);
}

static void cmdCalibrate(float grams) {
    if (grams <= 0.0f) {
        Serial.println("[TORQUE] usage: c<grams>, for example c500");
        return;
    }
    double avg;
    if (!averageRaw(10, 3000, &avg)) {
        Serial.println("[TORQUE] calibration failed: no data from HX711");
        return;
    }
    double delta = avg - (double)offsetCounts;
    if (fabs(delta) < 100.0) {
        Serial.println("[TORQUE] reading did not change: tare with no load first, then hang the weight and send c<grams>");
        return;
    }
    double newtons = (double)grams / 1000.0 * 9.80665;
    countsPerNewton = (float)(delta / newtons);
    prefs.putFloat("cpn", countsPerNewton);
    resetAccumulators();
    Serial.printf("[TORQUE] calibrated: %.2f counts/N (%.0f g = %.3f N)\n", countsPerNewton, grams, newtons);
}

static void cmdPrint() {
    double avg;
    if (!averageRaw(5, 2000, &avg)) {
        Serial.println("[TORQUE] no data from HX711");
        return;
    }
    Serial.printf("[TORQUE] raw %.0f, offset %ld, counts/N %.2f\n", avg, offsetCounts, countsPerNewton);
}

static void runCommand(char* cmd) {
    for (char* p = cmd; *p; p++) {
        if (*p >= 'A' && *p <= 'Z') *p = (char)(*p + 32);   // lower case
    }
    if (cmd[0] == 't') {
        cmdTare();
    } else if (cmd[0] == 'c') {
        const char* p = cmd + 1;
        if (strncmp(cmd, "cal", 3) == 0) p = cmd + 3;
        cmdCalibrate((float)atof(p));
    } else if (cmd[0] == 'p') {
        cmdPrint();
    } else {
        Serial.println("[TORQUE] commands: t (zero), c<grams> (calibrate), p (print)");
    }
}

void torqueHandleSerial() {
    static char buf[24];
    static size_t len = 0;
    while (Serial.available()) {
        char ch = (char)Serial.read();
        if (ch == '\n' || ch == '\r') {
            if (len > 0) {
                buf[len] = 0;
                len = 0;
                runCommand(buf);
            }
        } else if (len < sizeof(buf) - 1) {
            buf[len++] = ch;
        }
    }
}