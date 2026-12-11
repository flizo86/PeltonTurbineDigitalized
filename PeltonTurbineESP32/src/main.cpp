#include <Arduino.h>
#include <WiFi.h>
#include <WiFiUdp.h>

// Hardware Pin Assignment (Matches your exact D33 jumper wire!)
const int FLOW_SENSOR_PIN = 33;

// FS400A G1" Flowmeter Calibration Variables
volatile unsigned long pulseCount = 0;
unsigned long lastMillis = 0;
const unsigned long interval = 2000;   // Process & transmit every 500 milliseconds
const float BORE_AREA = 3.1416e-4;     // Internal fluid cross-sectional area (m²)

// Wireless Network Settings (Standalone Hotspot Configuration)
const char* ssid = "PeltonTurbineESP32";
const char* password = "fizzyl8k";
WiFiUDP udp;
const char* udpAddress = "192.168.4.255"; // Broadcast to all connected devices
const int udpPort = 5001;

// Hardware Interrupt Service Routine (ISR) - Fires on every single pulse edge
void IRAM_ATTR registryPulse() {
    pulseCount++;
}

void setup() {
    // Initialize standard USB Serial rail for your Ubuntu laptop connection
    Serial.begin(115200);
    
    // Configure your safe GPIO33 pin with an internal pullup filter
    pinMode(FLOW_SENSOR_PIN, INPUT_PULLUP);
    attachInterrupt(digitalPinToInterrupt(FLOW_SENSOR_PIN), registryPulse, RISING);

    // Boot up the standalone Wi-Fi network node using the integrated PCB antenna
    Serial.print("Initializing 'Pelton-Turbine-Net' Access Point...");
    WiFi.softAP(ssid, password);
    IPAddress IP = WiFi.softAPIP();
    Serial.print("Success! AP Gateway IP: ");
    Serial.println(IP);
    
    // Start listening on the UDP pipeline channel
    udp.begin(udpPort);
    lastMillis = millis();
}

void loop() {
    unsigned long currentMillis = millis();
    
    // Execute a non-blocking calculation check every 500ms window
    if (currentMillis - lastMillis >= interval) {

        // Read the Internal Silicon Die Temperature Sensor
        float cpuTemperature = temperatureRead(); // Returns precise chip temp in Celsius

        // Print the thermal diagnostics to your USB-C Serial Monitor
        Serial.print(" [SYSTEM CORES] CPU Core Temperature : ");
        Serial.print(cpuTemperature, 2);
        Serial.println(" °C");
        
        // Isolate and grab the accumulated pulse counter safely
        noInterrupts();
        unsigned long pulses = pulseCount;
        pulseCount = 0;
        interrupts();
        
        unsigned long duration = currentMillis - lastMillis;
        lastMillis = currentMillis;

        // FS400A Conversion Formula: Pulse Frequency (Hz) = 4.8 * Q (L/min)
        float frequency = (float)pulses / ((float)duration / 1000.0);
        float flowRateLmin = frequency / 4.8;
        
        // Continuity Equation Conversion: Velocity (v) = Flow Rate (Q) / Area (A)
        float flowRateM3s = (flowRateLmin / 60.0) / 1000.0;
        float velocityMs = (BORE_AREA > 0) ? (flowRateM3s / BORE_AREA) : 0.0;

        // Package the live fields into a flat JSON data structure
        String jsonPayload = "{";
        jsonPayload += "\"flow_rate_lmin\":" + String(flowRateLmin, 2) + "\n";
        jsonPayload += "\"flow_velocity_ms\":" + String(velocityMs, 2) + ",";
        jsonPayload += "\"torque_nm\":0.00,";
        jsonPayload += "\"shaft_rpm\":0.0,";
        jsonPayload += "\"mechanical_power_w\":0.00";
        jsonPayload += "}";

        // --- STREAM 1: WIRELESS NETWORK PACKET ---
        udp.beginPacket(udpAddress, udpPort);
        udp.print(jsonPayload);
        udp.endPacket();

        // --- STREAM 2: PHYSICAL USB DATA CORD ---
        // Blasts clean JSON text down your micro-USB cable straight to Ubuntu
        Serial.println(jsonPayload);
    }
}
