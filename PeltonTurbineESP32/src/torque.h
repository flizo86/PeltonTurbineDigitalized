#pragma once
#include <Arduino.h>

// ---- Two HX711 boards, one load cell on each (one per spring-balance side) ----
// HX711 #1
constexpr int CELL1_DT_PIN = 17;
constexpr int CELL1_SCK_PIN = 16;
// HX711 #2
constexpr int CELL2_DT_PIN = 19;
constexpr int CELL2_SCK_PIN = 18;
// Both boards: VCC -> 3V3, GND -> GND, load cell on E+, E-, A+, A- only.

// torque (Nm) = TORQUE_SIGN x (force1 - force2) x TORQUE_ARM_M
//
// TORQUE_ARM_M: distance from the shaft centre to the line of the force, in
//   metres (brake band over a pulley: pulley radius, plus half the rope
//   thickness). 0.05 is only a PLACEHOLDER. MEASURE YOURS and change it.
constexpr float TORQUE_ARM_M = 0.05f;

// +1 or -1. Flip it if the torque comes out negative when it should be positive.
constexpr float TORQUE_SIGN = 1.0f;

// Smoothing of each force reading: 1.0 = none, 0.5 = moderate, 0.2 = heavy.
constexpr float TORQUE_SMOOTHING = 0.5f;

void setupTorque();

// Call every loop. Reads each HX711 whenever it has a new sample ready.
void torquePoll();

// Runs one command line (already received by main.cpp from USB or Wi-Fi).
// Returns true if it was a torque command:
//   t           zero both cells (no load on them)
//   t1 / t2     zero one cell
//   c1 500      calibrate cell 1 with a known 500 g hanging on it
//   c2 500      calibrate cell 2 the same way (note the SPACE after c1 / c2)
//   p           print the raw readings of both cells
bool torqueRunCommand(char* line);

// Torque in Nm, from the samples since the last call. 0 if a cell is not
// calibrated or not responding.
float readTorqueNm();

// Last smoothed force of cell 1 or 2, in newtons (call after readTorqueNm()).
float readForceN(int cell);
// Execute a calibration command from USB or Wi-Fi; returns a user-facing result.
bool torqueExecuteCommand(String command, String& message);
