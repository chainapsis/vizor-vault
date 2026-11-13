import 'dart:ui';

import 'package:flutter/foundation.dart';

/// Build-mode policy shared by framework and root-isolate error callbacks.
/// Error objects and stacks are never persisted or sent through a bridge.
final class VaultErrorHandlers {
  const VaultErrorHandlers({
    required this.release,
    required this.debugReporter,
  });

  final bool release;
  final FlutterExceptionHandler debugReporter;

  void framework(FlutterErrorDetails details) {
    // Value-free production output: KeystoneHQ/keystone3-firmware 3.2.0,
    // commit 3690bf1f, src/main.c:130-138; principle only, no code reused.
    // Do not stringify either the error or stack in a production process.
    if (!release) debugReporter(details);
  }

  bool uncaught(Object error, StackTrace stack) {
    framework(FlutterErrorDetails(exception: error, stack: stack));
    return true;
  }
}

void installVaultErrorHandlers() {
  final handlers = VaultErrorHandlers(
    release: kReleaseMode,
    debugReporter: FlutterError.presentError,
  );
  FlutterError.onError = handlers.framework;
  PlatformDispatcher.instance.onError = handlers.uncaught;
}
