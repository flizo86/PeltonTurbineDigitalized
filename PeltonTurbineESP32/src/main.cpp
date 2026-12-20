#include <Arduino.h>
#include <WiFi.h>
#include <WiFiUdp.h>
#include "flowmeter.h"
#include "tachometer.h"
#include "torque.h"

constexpr unsigned long INTERVAL_MS = 1000;   // measure & transmit every 200 ms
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
    setupTorque();

    Serial.print("Starting access point...");
    WiFi.softAP(ssid, password);
    IPAddress IP = WiFi.softAPIP();
    Serial.print("Success! AP Gateway IP: ");
    Serial.println(IP);

    udp.begin(udpPort);
    lastMillis = millis();
}

void loop() {
    torquePoll();            // read both HX711 boards whenever a new sample is ready
    torqueHandleSerial();    // calibration commands typed in the serial monitor

    unsigned long currentMillis = millis();
    unsigned long duration = currentMillis - lastMillis;

    if (duration >= INTERVAL_MS) {
        lastMillis = currentMillis;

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
        jsonPayload += "\"shaft_rpm\":" + String(shaftRpm, 2);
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