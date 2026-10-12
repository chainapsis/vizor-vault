import 'package:flutter/material.dart';

import 'data/native_service.dart';
import 'ui/seal_controller.dart';
import 'ui/seal_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(SealApp(controller: SealController(PlatformNativeService())));
}

class SealApp extends StatelessWidget {
  const SealApp({super.key, required this.controller});

  final SealController controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Offline signer',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFBBA36B),
          brightness: Brightness.dark,
          surface: const Color(0xFF121C18),
        ),
        scaffoldBackgroundColor: const Color(0xFF121C18),
        useMaterial3: true,
      ),
      home: SealScreen(controller: controller),
    );
  }
}
