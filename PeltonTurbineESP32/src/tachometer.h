#pragma once
#include <Arduino.h>
 
// FC-51 IR sensor on GPIO32 (power it from 3.3 V, not 5 V,
// otherwise its output can go above what the ESP32 pin tolerates)
constexpr int SPEED_SENSOR_PIN = 32;
 
// How many marks / reflective strips / holes pass the sensor per shaft turn.
// With 1 mark, one pulse = one revolution. CHANGE THIS to match your shaft.
constexpr int PULSES_PER_REV = 1;
 
void setupTachometer();
 
// Returns the shaft speed in RPM averaged over the last `durationMs`
// milliseconds, then resets the pulse counter.
float readShaftRpm(unsigned long durationMs);
 