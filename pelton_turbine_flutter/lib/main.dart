import 'dart:io';

import 'package:flutter/material.dart';

import 'screens/desktop.dart';
import 'screens/android.dart';

void main() {
  runApp(
    Platform.isAndroid
        ? const MaterialApp(
            debugShowCheckedModeBanner: false,
            home: AndroidDashboard(),
          )
        : const PeltonDashboardApp(),
  );
}