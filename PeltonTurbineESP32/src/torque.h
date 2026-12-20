#pragma once
#include <Arduino.h>

// ---- HX711 wiring (single load cell, channel A, gain 128) ----
constexpr int TORQUE_DT_PIN = 19;    // HX711 DT  (data)  -> GPIO19
constexpr int TORQUE_SCK_PIN = 18;   // HX711 SCK (clock) -> GPIO18
// HX711 VCC -> 3V3, GND -> GND. Load cell on E+, E-, A+, A- only.

// ---- Turning the measured force into torque ----
//   torque (Nm) = (measured force (N) - TORQUE_OPPOSING_FORCE_N) x TORQUE_ARM_M
//
// TORQUE_ARM_M: distance from the shaft centre to the line of the force, in
//   metres (for a brake band over a pulley: pulley radius, plus half the rope
//   thickness). 0.05 is only a PLACEHOLDER. MEASURE YOURS and change it.
constexpr float TORQUE_ARM_M = 0.05f;

// If the other end of the brake band carries a known fixed load (for example a
// hanging weight), put its force here in newtons. Leave 0 if the load cell
// measures the whole braking force by itself.
constexpr float TORQUE_OPPOSING_FORCE_N = 0.0f;

// +1 or -1. Flip it if pulling the way you expect gives a negative number.
constexpr float TORQUE_SIGN = 1.0f;

// Smoothing of the force reading: 1.0 = none, 0.5 = moderate, 0.2 = heavy.
// Smaller values are steadier but react more slowly.
constexpr float TORQUE_SMOOTHING = 0.5f;

void setupTorque();

// Call as often as you like (every loop). Reads the HX711 whenever it has a
// new sample ready, without waiting.
void torquePoll();

// Call every loop. Listens for calibration commands typed in the serial monitor:
//   t           tare: set the current load as zero
//   c<grams>    calibrate: hang a known mass (e.g. c500 for 500 g), after taring
//   p           print the current raw reading
void torqueHandleSerial();

// Returns the torque in Nm, averaged over the samples since the last call.
// Returns 0 until calibrated, or if the HX711 is not responding.
float readTorqueNm();