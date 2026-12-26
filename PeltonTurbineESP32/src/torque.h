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

// Torque in Nm, from the samples since the last call. 0 if a cell is not
// calibrated or not responding.
float readTorqueNm();

// Last smoothed force of cell 1 or 2, in newtons (call after readTorqueNm()).
float readForceN(int cell);

// ---- Commands (from USB or Wi-Fi) ----
//   t / t1 / t2            zero both cells / one cell (no load on them)
//   c1 500 / c2 500        calibrate with a known 500 g (note the SPACE)
//   p                      print the raw readings of both cells
// Returns false if the text is not a torque command.
bool torqueRunCommand(const char* cmd);

// Result of the last zero / calibrate command.
constexpr int TORQUE_RES_NONE = 0;
constexpr int TORQUE_RES_OK = 1;
constexpr int TORQUE_RES_NO_DATA = 2;
constexpr int TORQUE_RES_NO_CHANGE = 3;
constexpr int TORQUE_RES_BAD_WEIGHT = 4;

unsigned torqueCommandSeq();      // goes up by 1 after each zero / calibrate
int torqueCommandResult();

// Cell status, cell = 0 or 1
long torqueCellRaw(int cell);          // latest raw HX711 reading
bool torqueCellAlive(int cell);        // sample received in the last 2 s
bool torqueCellCalibrated(int cell);