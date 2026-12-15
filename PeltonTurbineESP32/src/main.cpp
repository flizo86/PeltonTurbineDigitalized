#include <Arduino.h>
#include <WiFi.h>
#include <WiFiUdp.h>
#include "flowmeter.h"
#include "tachometer.h"

constexpr unsigned long INTERVAL_MS = 1000;  // measure & transmit once per second
constexpr float BORE_AREA = 3.1416e-4f;      // internal pipe cross-section (m^2)

// Wireless network settings (the ESP32 creates its own hotspot)
const char* ssid = "Group09";
const char* password = "group9pelton";
WiFiUDP udp;
const char* udpAddress = "192.168.4.255";    // broadcast to everything connected
const int udpPort = 5001;

unsigned long lastMillis = 0;

void setup() {
    Serial.begin(115200);

    setupFlowmeter();
    setupTachometer();

    Serial.print("Starting access point...");
    WiFi.softAP(ssid, password);
    IPAddress IP = WiFi.softAPIP();
    Serial.print("Success! AP Gateway IP: ");
    Serial.println(IP);

    udp.begin(udpPort);
    lastMillis = millis();
}

void loop() {
    unsigned long currentMillis = millis();
    unsigned long duration = currentMillis - lastMillis;

    if (duration >= INTERVAL_MS) {
        lastMillis = currentMillis;

        float cpuTemperature = temperatureRead();
        Serial.print(" [SYSTEM CORES] CPU Core Temperature : ");
        Serial.print(cpuTemperature, 2);
        Serial.println(" °C");

        // Each module reads and resets its own counter over the same window.
        float flowRateLmin = readFlowRateLmin(duration);
        unsigned long tachPulses = 0;
        float shaftRpm = readShaftRpm(&tachPulses);

        // Continuity equation: velocity = flow rate / area
        float flowRateM3s = (flowRateLmin / 60.0f) / 1000.0f;
        float velocityMs = flowRateM3s / BORE_AREA;

        String jsonPayload = "{";
        jsonPayload += "\"flow_rate_lmin\":" + String(flowRateLmin, 2) + ",";
        jsonPayload += "\"flow_velocity_ms\":" + String(velocityMs, 2) + ",";
        jsonPayload += "\"torque_nm\":0.00,";
        jsonPayload += "\"shaft_rpm\":" + String(shaftRpm, 2);
        jsonPayload += "}";

        if (TACH_DEBUG) {
            Serial.print(" [TACH] pulses this second: ");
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