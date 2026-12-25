import 'package:flutter/material.dart';

import 'app.dart';
import 'core/di/mazphere_dependencies.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final dependencies = MazphereDependencies.production();
  runApp(MazphereApp(dependencies: dependencies));
}
