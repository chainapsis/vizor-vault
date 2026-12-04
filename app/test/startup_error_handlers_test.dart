import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/main.dart' as app;

void main() {
  testWidgets('real app startup installs framework and root-isolate handlers', (
    tester,
  ) async {
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      throw MissingPluginException(call.method);
    });
    final priorFramework = FlutterError.onError;
    final priorDispatcher = PlatformDispatcher.instance.onError;
    final priorPresenter = FlutterError.presentError;
    final errors = <FlutterErrorDetails>[];
    try {
      FlutterError.presentError = errors.add;
      await tester.runAsync(app.main);
      expect(calls, isNot(contains('appAppearanceRead')));
      expect(calls, isNot(contains('appAppearanceWrite')));
      expect(calls, isNot(contains('vaultHomeImageRead')));
      expect(calls, isNot(contains('vaultHomeImageWrite')));
      expect(FlutterError.onError, isNot(same(priorFramework)));
      expect(PlatformDispatcher.instance.onError, isNot(same(priorDispatcher)));
      final details = FlutterErrorDetails(
        exception: StateError('public startup fixture'),
      );
      FlutterError.onError!(details);
      expect(errors.single, same(details));
      expect(
        PlatformDispatcher.instance.onError!(
          StateError('public isolate fixture'),
          StackTrace.empty,
        ),
        isTrue,
      );
      expect(errors, hasLength(2));
      // Supersede runApp's pending root before it starts any native work.
      runApp(const SizedBox.shrink());
      await tester.pump();
    } finally {
      FlutterError.onError = priorFramework;
      PlatformDispatcher.instance.onError = priorDispatcher;
      FlutterError.presentError = priorPresenter;
      messenger.setMockMethodCallHandler(channel, null);
    }
  });
}
