import 'package:flutter/material.dart';

import 'data/native_service.dart';
import 'ui/app_controller.dart';
import 'ui/app_theme.dart';
import 'ui/product_shell.dart';
import 'ui/qr_camera.dart';
import 'ui/seal_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(SealApp(controller: SealController(PlatformNativeService())));
}

class SealApp extends StatefulWidget {
  const SealApp({
    super.key,
    required this.controller,
    this.cameraBuilder,
    this.startInSyntheticReview = false,
  });

  final SealController controller;
  final CameraBuilder? cameraBuilder;
  final bool startInSyntheticReview;

  @override
  State<SealApp> createState() => _SealAppState();
}

class _SealAppState extends State<SealApp> {
  late final AppController _appController = AppController(
    widget.controller,
    initialStage: widget.startInSyntheticReview
        ? AppStage.syntheticReview
        : AppStage.welcome,
  );

  @override
  void dispose() {
    _appController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Offline signer',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(Brightness.light),
      darkTheme: buildAppTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      home: ProductShell(
        controller: _appController,
        cameraBuilder: widget.cameraBuilder,
      ),
    );
  }
}
