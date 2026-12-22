#include <Arduino.h>
#include <WiFi.h>
#include <WiFiUdp.h>
#include <ctype.h>
#include <stdlib.h>
#include <string.h>
#include "flowmeter.h"
#include "tachometer.h"
#include "torque.h"

// How often a reading is sent. The app changes this by sending "interval <ms>"
// over USB or Wi-Fi, so this is only the value used right after power-up.
constexpr unsigned long DEFAULT_INTERVAL_MS = 200;
constexpr unsigned long MIN_INTERVAL_MS = 50;
constexpr unsigned long MAX_INTERVAL_MS = 60000;
constexpr float BORE_AREA = 3.1416e-4f;      // internal pipe cross-section (m^2)

// Wireless network settings (the ESP32 creates its own hotspot)
const char* ssid = "Group09";
const char* password = "group9pelton";
WiFiUDP udp;
const char* udpAddress = "192.168.4.255";    // broadcast to everything connected
const int udpPort = 5001;

unsigned long intervalMs = DEFAULT_INTERVAL_MS;
unsigned long nextReportMs = 0;              // when the next reading is due

// ---------------------------------------------------------------- commands
// One command line, from the serial monitor, the app over USB, or the app over Wi-Fi.
void handleLine(char* line) {
    while (*line == ' ') line++;
    size_t n = strlen(line);
    while (n > 0 && (line[n - 1] == ' ' || line[n - 1] == '\r' || line[n - 1] == '\n')) line[--n] = 0;
    if (n == 0 || line[0] == '{') return;            // empty, or one of our own JSON packets
    for (char* p = line; *p; p++) *p = (char)tolower((unsigned char)*p);

    if (strncmp(line, "interval", 8) == 0) {
        long v = atol(line + 8);
        if (v < (long)MIN_INTERVAL_MS || v > (long)MAX_INTERVAL_MS) {
            Serial.printf("[CMD] interval must be %lu to %lu ms\n", MIN_INTERVAL_MS, MAX_INTERVAL_MS);
            return;
        }
        if ((unsigned long)v != intervalMs) {
            intervalMs = (unsigned long)v;
            nextReportMs = millis() + intervalMs;
            Serial.printf("[CMD] interval set to %lu ms\n", intervalMs);
        }
        return;
    }
    if (!torqueRunCommand(line)) {
        Serial.println("[CMD] unknown command. Try: interval <ms>, t, c1 <grams>, c2 <grams>, p");
    }
}

void pollCommands() {
    // USB serial
    static char sbuf[48];
    static size_t slen = 0;
    while (Serial.available()) {
        char ch = (char)Serial.read();
        if (ch == '\n' || ch == '\r') {
            if (slen > 0) {
                sbuf[slen] = 0;
                slen = 0;
                handleLine(sbuf);
            }
        } else if (slen < sizeof(sbuf) - 1) {
            sbuf[slen++] = ch;
        }
    }
    // Wi-Fi (UDP), sent by the app to the ESP32
    int size = udp.parsePacket();
    if (size > 0) {
        char ubuf[48];
        int len = udp.read(ubuf, sizeof(ubuf) - 1);
        if (len > 0) {
            ubuf[len] = 0;
            handleLine(ubuf);
        }
    }
}

// ------------------------------------------------------------------- setup
void setup() {
    Serial.begin(115200);

    setupFlowmeter();
    setupTachometer();
    setupTorque();

    Serial.print("Starting access point...");
    WiFi.softAP(ssid, password);
    IPAddress IP = WiFi.softAPIP();
    Serial.print("Success! AP Gateway IP: ");
    Serial.println(IP);

    udp.begin(udpPort);
    nextReportMs = millis() + intervalMs;
}

void loop() {
<<<<<<< HEAD
    torquePoll();        // read both HX711 boards whenever a new sample is ready
    pollCommands();      // interval and calibration commands
=======
    torquePoll();            // read both HX711 boards whenever a new sample is ready
    torqueHandleSerial();    // calibration commands typed in the serial monitor
    int packetSize = udp.parsePacket();
    if (packetSize > 0) {
        char command[64];
        int n = udp.read(command, sizeof(command) - 1);
        if (n > 0) {
            command[n] = 0;
            IPAddress sender = udp.remoteIP();
            uint16_t senderPort = udp.remotePort();
            String message;
            bool ok = torqueExecuteCommand(String(command), message);
            String response = String("{\"calibration_ok\":") + (ok ? "true" : "false") +
                ",\"calibration_message\":\"" + message + "\"}";
            udp.beginPacket(sender, senderPort);
            udp.print(response);
            udp.endPacket();
        }
    }
>>>>>>> 4e3f177 (Changes)

    unsigned long now = millis();
    if ((long)(now - nextReportMs) >= 0) {
        // Fixed-rate schedule: no drift, so rows are evenly spaced in time.
        nextReportMs += intervalMs;
        if ((long)(now - nextReportMs) >= 0) nextReportMs = now + intervalMs;   // fell behind: do not burst

        float cpuTemperature = temperatureRead();
        Serial.print(" [SYSTEM CORES] CPU Core Temperature : ");
        Serial.print(cpuTemperature, 2);
        Serial.println(" °C");

        // Each module times its own pulses with the microsecond timer.
        float flowRateLmin = readFlowRateLmin();
        unsigned long tachPulses = 0;
        float shaftRpm = readShaftRpm(&tachPulses);
        float torqueNm = readTorqueNm();
        float force1N = readForceN(0);
        float force2N = readForceN(1);

        // Continuity equation: velocity = flow rate / area
        float flowRateM3s = (flowRateLmin / 60.0f) / 1000.0f;
        float velocityMs = flowRateM3s / BORE_AREA;

        String jsonPayload = "{";
        jsonPayload += "\"flow_rate_lmin\":" + String(flowRateLmin, 3) + ",";
        jsonPayload += "\"flow_velocity_ms\":" + String(velocityMs, 3) + ",";
        jsonPayload += "\"torque_nm\":" + String(torqueNm, 3) + ",";
        jsonPayload += "\"force1_n\":" + String(force1N, 3) + ",";
        jsonPayload += "\"force2_n\":" + String(force2N, 3) + ",";
        jsonPayload += "\"shaft_rpm\":" + String(shaftRpm, 2) + ",";
        jsonPayload += "\"interval_ms\":" + String(intervalMs) + ",";
        jsonPayload += "\"t_ms\":" + String(now);          // ESP32 clock, used by the app for exact timing
        jsonPayload += "}";

        if (TACH_DEBUG) {
            Serial.print(" [TACH] pulses this reading: ");
            Serial.println(tachPulses);
        }

        // Stream 1: Wi-Fi
        udp.beginPacket(udpAddress, udpPort);
        udp.print(jsonPayload);
        udp.endPacket();

        // Stream 2: USB cable
        Serial.println(jsonPayload);
    }
}