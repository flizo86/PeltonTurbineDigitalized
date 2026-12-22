#include "torque.h"
#include <Preferences.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static portMUX_TYPE hxMux = portMUX_INITIALIZER_UNLOCKED;
static Preferences prefs;

struct Cell {
    int dt;
    int sck;
    const char* keyOffset;     // flash keys for the calibration
    const char* keyCpn;
    long offset;               // raw reading at zero load
    float cpn;                 // counts per newton, 0 = not calibrated yet
    double sum;                // raw samples since the last readTorqueNm()
    unsigned long count;
    unsigned long lastSampleMs;
    unsigned long lastWarnMs;
    bool filteredValid;
    float forceN;              // smoothed force
};

static Cell cells[2] = {
    {CELL1_DT_PIN, CELL1_SCK_PIN, "off1", "cpn1", 0, 0.0f, 0, 0, 0, 0, false, 0.0f},
    {CELL2_DT_PIN, CELL2_SCK_PIN, "off2", "cpn2", 0, 0.0f, 0, 0, 0, 0, false, 0.0f},
};

// Reads one sample from a cell if it has one ready. Does not wait.
static bool readRaw(Cell& c, long* out) {
    if (digitalRead(c.dt) == HIGH) return false;   // DT low = data ready

    uint32_t value = 0;
    // Interrupts off while clocking: the HX711 powers down if SCK stays high
    // for more than about 60 us.
    portENTER_CRITICAL(&hxMux);
    for (int i = 0; i < 24; i++) {
        digitalWrite(c.sck, HIGH);
        delayMicroseconds(1);
        value = (value << 1) | (uint32_t)(digitalRead(c.dt) ? 1 : 0);
        digitalWrite(c.sck, LOW);
        delayMicroseconds(1);
    }
    // 25th pulse: next conversion uses channel A, gain 128
    digitalWrite(c.sck, HIGH);
    delayMicroseconds(1);
    digitalWrite(c.sck, LOW);
    delayMicroseconds(1);
    portEXIT_CRITICAL(&hxMux);

    if (value & 0x800000UL) value |= 0xFF000000UL;   // 24-bit two's complement
    *out = (long)(int32_t)value;
    return true;
}

// Blocking average of n samples (only used by the typed commands).
static bool averageRaw(Cell& c, int n, unsigned long timeoutMs, double* avg) {
    double sum = 0;
    int got = 0;
    unsigned long start = millis();
    while (got < n && (millis() - start) < timeoutMs) {
        long r;
        if (readRaw(c, &r)) {
            sum += r;
            got++;
            c.lastSampleMs = millis();
        }
        delay(1);
    }
    if (got < n) return false;
    *avg = sum / got;
    return true;
}

static void resetCell(Cell& c) {
    c.sum = 0;
    c.count = 0;
    c.filteredValid = false;
}

void setupTorque() {
    prefs.begin("torque", false);
    for (int i = 0; i < 2; i++) {
        Cell& c = cells[i];
        pinMode(c.sck, OUTPUT);
        digitalWrite(c.sck, LOW);          // SCK low = HX711 awake
        pinMode(c.dt, INPUT);
        c.offset = prefs.getLong(c.keyOffset, 0);
        c.cpn = prefs.getFloat(c.keyCpn, 0.0f);
        c.lastSampleMs = millis();
        if (c.cpn == 0.0f) {
            Serial.printf("[TORQUE] cell %d not calibrated yet\n", i + 1);
        } else {
            Serial.printf("[TORQUE] cell %d calibration loaded: offset %ld, %.2f counts/N\n", i + 1, c.offset, c.cpn);
        }
    }
    Serial.printf("[TORQUE] arm = %.3f m (set TORQUE_ARM_M to your real value)\n", TORQUE_ARM_M);
    Serial.println("[TORQUE] commands: t (zero), c1 <grams> / c2 <grams> (calibrate), p (raw readings)");
}

void torquePoll() {
    for (int i = 0; i < 2; i++) {
        Cell& c = cells[i];
        long raw;
        if (readRaw(c, &raw)) {
            c.sum += raw;
            c.count++;
            c.lastSampleMs = millis();
        }
    }
}

// Updates the smoothed force of one cell. Returns false if it cannot be used.
static bool updateCell(int i) {
    Cell& c = cells[i];
    unsigned long now = millis();

    if (now - c.lastSampleMs > 2000) {
        if (now - c.lastWarnMs >= 5000) {
            c.lastWarnMs = now;
            Serial.printf("[TORQUE] no data from HX711 #%d: check VCC=3V3, GND, DT=GPIO%d, SCK=GPIO%d\n",
                          i + 1, c.dt, c.sck);
        }
        resetCell(c);
        return false;
    }
    if (c.cpn == 0.0f) {
        if (now - c.lastWarnMs >= 10000) {
            c.lastWarnMs = now;
            Serial.printf("[TORQUE] cell %d not calibrated: send t, then c%d <grams>\n", i + 1, i + 1);
        }
        resetCell(c);
        return false;
    }

    if (c.count > 0) {
        double avgRaw = c.sum / (double)c.count;
        c.sum = 0;
        c.count = 0;
        float f = (float)((avgRaw - (double)c.offset) / (double)c.cpn);
        if (!c.filteredValid) {
            c.forceN = f;
            c.filteredValid = true;
        } else {
            c.forceN += TORQUE_SMOOTHING * (f - c.forceN);
        }
    }
    // (no new sample since the last call: keep the previous value)
    return c.filteredValid;
}

float readTorqueNm() {
    bool ok1 = updateCell(0);
    bool ok2 = updateCell(1);
    if (!ok1 || !ok2) return 0.0f;
    return TORQUE_SIGN * (cells[0].forceN - cells[1].forceN) * TORQUE_ARM_M;
}

float readForceN(int cell) {
    if (cell < 0 || cell > 1) return 0.0f;
    return cells[cell].filteredValid ? cells[cell].forceN : 0.0f;
}

// ---------------------------------------------------------------- commands
static bool tareCell(int i) {
    Cell& c = cells[i];
    double avg;
    if (!averageRaw(c, 10, 3000, &avg)) {
        Serial.printf("[TORQUE] tare cell %d failed: no data from HX711 #%d\n", i + 1, i + 1);
        return false;
    }
    c.offset = (long)llround(avg);
    prefs.putLong(c.keyOffset, c.offset);
    resetCell(c);
    Serial.printf("[TORQUE] cell %d zero set: offset %ld counts\n", i + 1, c.offset);
    return true;
}

static bool calibrateCell(int i, float grams) {
    Cell& c = cells[i];
    if (grams <= 0.0f) {
        Serial.printf("[TORQUE] usage: c%d <grams>, for example c%d 500\n", i + 1, i + 1);
        return false;
    }
    double avg;
    if (!averageRaw(c, 10, 3000, &avg)) {
        Serial.printf("[TORQUE] calibration failed: no data from HX711 #%d\n", i + 1);
        return false;
    }
    double delta = avg - (double)c.offset;
    if (fabs(delta) < 100.0) {
        Serial.printf("[TORQUE] cell %d reading did not change: send t with no load first, then hang the weight and send c%d <grams>\n",
                      i + 1, i + 1);
        return false;
    }
    double newtons = (double)grams / 1000.0 * 9.80665;
    c.cpn = (float)(delta / newtons);
    prefs.putFloat(c.keyCpn, c.cpn);
    resetCell(c);
    Serial.printf("[TORQUE] cell %d calibrated: %.2f counts/N (%.0f g = %.3f N)\n", i + 1, c.cpn, grams, newtons);
    return true;
}

static void printRaw() {
    for (int i = 0; i < 2; i++) {
        double avg;
        if (averageRaw(cells[i], 5, 2000, &avg)) {
            Serial.printf("[TORQUE] cell %d raw %.0f (offset %ld, %.2f counts/N)\n", i + 1, avg, cells[i].offset, cells[i].cpn);
        } else {
            Serial.printf("[TORQUE] cell %d: no data from HX711 #%d (DT=GPIO%d, SCK=GPIO%d)\n",
                          i + 1, i + 1, cells[i].dt, cells[i].sck);
        }
    }
}


bool torqueExecuteCommand(String command, String& message) {
    command.trim(); command.toLowerCase();
    if (command == "t" || command == "t1" || command == "t2") {
        bool ok = true;
        if (command != "t2") ok = tareCell(0) && ok;
        if (command != "t1") ok = tareCell(1) && ok;
        message = ok ? "Zero completed" : "Zero failed: check HX711 connection";
        return ok;
    }
    if (command.startsWith("c1 ") || command.startsWith("c2 ")) {
        String weight = command.substring(3); weight.trim();
        float grams = weight.toFloat();
        if (grams <= 0 || !isfinite(grams)) {
            message = "Enter a positive calibration weight in grams"; return false;
        }
        int cell = command[1] - '1';
        bool ok = calibrateCell(cell, grams);
        message = ok ? "Cell " + String(cell + 1) + " calibrated" :
                       "Calibration failed: check zero, weight and HX711";
        return ok;
    }
    message = "Unknown calibration command";
    return false;
}
static void runCommand(char* cmd) {
    for (char* p = cmd; *p; p++) {
        if (*p >= 'A' && *p <= 'Z') *p = (char)(*p + 32);   // lower case
    }
    if (cmd[0] == 't') {
        if (cmd[1] == '1') tareCell(0);
        else if (cmd[1] == '2') tareCell(1);
        else { tareCell(0); tareCell(1); }
    } else if (cmd[0] == 'c' && (cmd[1] == '1' || cmd[1] == '2') && cmd[2] == ' ') {
        calibrateCell(cmd[1] - '1', (float)atof(cmd + 3));
    } else if (cmd[0] == 'p') {
        printRaw();
    } else {
        Serial.println("[TORQUE] commands: t (zero both), t1 / t2, c1 <grams> / c2 <grams> (with a space), p");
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