import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/error_reporting.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'release framework and root-isolate failures never reach the console',
    () {
      final priorPrint = debugPrint;
      final messages = <String?>[];
      final forwarded = <FlutterErrorDetails>[];
      debugPrint = (message, {wrapWidth}) => messages.add(message);
      FlutterError.resetErrorCount();
      try {
        final handlers = VaultErrorHandlers(
          release: true,
          debugReporter: (details) {
            forwarded.add(details);
            FlutterError.dumpErrorToConsole(details, forceReport: true);
          },
        );
        handlers.framework(
          FlutterErrorDetails(
            exception: StateError('PUBLIC-CANARY profile_picture_03.webp'),
            stack: StackTrace.fromString('PUBLIC-CANARY framework-stack'),
          ),
        );
        expect(
          handlers.uncaught(
            StateError('PUBLIC-CANARY uncaught-value'),
            StackTrace.fromString('PUBLIC-CANARY isolate-stack'),
          ),
          isTrue,
        );
        expect(forwarded, isEmpty);
        expect(messages, isEmpty);
      } finally {
        debugPrint = priorPrint;
        FlutterError.resetErrorCount();
      }
    },
  );

  test(
    'debugging still receives original error details without eager formatting',
    () {
      final errors = <FlutterErrorDetails>[];
      final handlers = VaultErrorHandlers(
        release: false,
        debugReporter: errors.add,
      );
      final error = StateError('public fixture');
      final stack = StackTrace.fromString('public fixture stack');
      final details = FlutterErrorDetails(exception: error, stack: stack);
      handlers.framework(details);
      expect(errors.single, same(details));
      expect(handlers.uncaught(error, stack), isTrue);
      expect(errors.last.exception, same(error));
      expect(errors.last.stack, same(stack));
    },
  );

  test('installation covers both framework and dispatcher callbacks', () {
    final framework = FlutterError.onError;
    final dispatcher = PlatformDispatcher.instance.onError;
    final presenter = FlutterError.presentError;
    final errors = <FlutterErrorDetails>[];
    try {
      FlutterError.presentError = errors.add;
      installVaultErrorHandlers();
      FlutterError.reportError(
        FlutterErrorDetails(exception: StateError('public fixture')),
      );
      expect(
        PlatformDispatcher.instance.onError!(
          StateError('public fixture'),
          StackTrace.empty,
        ),
        isTrue,
      );
      expect(errors, hasLength(2));
    } finally {
      FlutterError.onError = framework;
      PlatformDispatcher.instance.onError = dispatcher;
      FlutterError.presentError = presenter;
    }
  });
}
