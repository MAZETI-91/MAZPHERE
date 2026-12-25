import 'package:flutter/material.dart';

import 'core/constants/app_constants.dart';
import 'core/di/mazphere_dependencies.dart';
import 'core/theme/mazphere_theme.dart';
import 'features/gallery/presentation/home_screen.dart';

class MazphereApp extends StatelessWidget {
  const MazphereApp({super.key, required this.dependencies});

  final MazphereDependencies dependencies;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppConstants.appName,
      debugShowCheckedModeBanner: false,
      theme: MazphereTheme.darkTheme(),
      home: HomeScreen(dependencies: dependencies),
    );
  }
}
