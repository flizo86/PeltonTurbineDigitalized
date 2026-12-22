import 'package:flutter/material.dart';

// ======================================================================
//  SENSOR / UNIT DEFINITIONS
//  The ESP32 always sends base units: L/min, m/s, RPM, Nm.
//  Every unit below says which base quantity it uses and how to convert.
// ======================================================================
class UnitDef {
  final String label; // shown in the dropdown and in the file header
  final String quantity; // key in the live data map
  final String qName; // human name of the quantity
  final double factor; // value_in_unit = base_value * factor
  
  const UnitDef(
  this.label, 
  this.quantity, 
  this.qName, 
  this.factor
  );
}

class SensorDef {
  final String id;
  final String title;
  final String subtitle;
  final String? note;
  final IconData icon;
  final List<UnitDef> units;

  const SensorDef({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.units,
    this.note,
  });
}

// FLOW SENSOR (FS400A G1")
const SensorDef kFlowSensor = SensorDef(
  id: 'flow',
  title: 'FS400A G1" Flowmeter',
  subtitle: 'Hall-effect water flow sensor',
  icon: Icons.water_drop,
  units: [
    UnitDef('L/min', 'flow_rate', 'Flow rate', 1.0),
    UnitDef('L/s', 'flow_rate', 'Flow rate', 1 / 60),
    UnitDef('m³/h', 'flow_rate', 'Flow rate', 0.06),
    UnitDef('m³/s', 'flow_rate', 'Flow rate', 1 / 60000),
    UnitDef('GPM', 'flow_rate', 'Flow rate', 0.264172),
    UnitDef('m/s', 'velocity', 'Flow velocity', 1.0),
    UnitDef('cm/s', 'velocity', 'Flow velocity', 100.0),
    UnitDef('ft/s', 'velocity', 'Flow velocity', 3.28084),
  ],
);

// IR OPTICAL SENSOR (FC-51 or TCRT5000)
const SensorDef kRpmSensor = SensorDef(
  id: 'rpm',
  title: 'TCRT5000 Shaft Speed',
  subtitle: 'Reflective IR sensor',
  note: 'Not wired yet: shows 0 until the ESP32 firmware sends shaft_rpm.',
  icon: Icons.autorenew,
  units: [
    UnitDef('RPM', 'rpm', 'Shaft speed', 1.0),
    UnitDef('rev/s', 'rpm', 'Shaft speed', 1 / 60),
    UnitDef('rad/s', 'rpm', 'Shaft speed', 0.10471975512),
  ],
);

//  LOAD CELL 1
const SensorDef kLoadCell1 = SensorDef(
  id: 'load1', 
  title: 'Load Cell 1', 
  subtitle: 'HX711 force 1', 
  icon: Icons.scale, 
  units: [
    UnitDef('N', 'force1', 'Load cell 1 force', 1.0), 
    UnitDef('kgf', 'force1', 'Load cell 1 force', 1 / 9.80665)
  ]
);

// LOAD CELL 2
const SensorDef kLoadCell2 = SensorDef(
  id: 'load2', 
  title: 'Load Cell 2', 
  subtitle: 'HX711 force 2', 
  icon: Icons.scale, 
  units: [
    UnitDef('N', 'force2', 'Load cell 2 force', 1.0), 
    UnitDef('kgf', 'force2', 'Load cell 2 force', 1 / 9.80665)
  ]
);

// TORQUE SENSOR
const SensorDef kTorqueSensor = SensorDef(
  id: 'torque',
  title: 'Torque Meter',
  subtitle: 'Shaft torque',
  note: 'Not wired yet: shows 0 until the ESP32 firmware sends torque_nm.',
  icon: Icons.bolt,
  units: [
    UnitDef('Nm', 'torque', 'Torque', 1.0),
    UnitDef('N·cm', 'torque', 'Torque', 100.0),
    UnitDef('N·mm', 'torque', 'Torque', 1000.0),
    UnitDef('kgf·cm', 'torque', 'Torque', 10.19716),
    UnitDef('lbf·in', 'torque', 'Torque', 8.850746),
  ],
);

// LIST OF SENSORS
const List<SensorDef> kSensors = [
  kFlowSensor, 
  kRpmSensor, 
  kTorqueSensor
];