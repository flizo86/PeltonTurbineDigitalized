#pragma once
#include <Arduino.h>

// TCRT5000 IR sensor, D0 pin on GPIO4. Power the module from 3.3 V so its
// output never goes above what the ESP32 pin tolerates.
// (If your sensor is wired to a different pin, change this number.)
constexpr int SPEED_SENSOR_PIN = 4;

// How many pulses you get per shaft turn = number of marks / reflective strips /
// holes that pass the sensor in ONE revolution. This MUST match your target,
// otherwise the RPM is wrong by exactly that factor.
<<<<<<< HEAD
constexpr int PULSES_PER_REV = 2;
=======
constexpr int PULSES_PER_REV = 2;   // 2 matched the RS PRO on your rig
>>>>>>> 793c87e (Changes)

// Chatter filter: edges closer together than this are ignored (microseconds).
// Rule of thumb: less than HALF of the shortest real gap between two pulses.
// Real gap (us) = 60,000,000 / (max RPM x PULSES_PER_REV).
constexpr unsigned long MIN_PULSE_GAP_US = 2000;

// Report 0 RPM when no pulse has arrived for this long (microseconds).
constexpr unsigned long ZERO_AFTER_US = 2000000;

// Prints "[TACH] pulses ..." lines on the serial monitor to help you check
// how many pulses you really get per revolution. The app ignores these lines.
constexpr bool TACH_DEBUG = true;

void setupTachometer();

// Returns the shaft speed in RPM. It measures the exact time between pulses
// (microsecond timer), so it is not limited to whole-pulse steps per second.
// `pulsesInWindow` (optional) receives how many pulses arrived since last call.
float readShaftRpm(unsigned long* pulsesInWindow = nullptr);