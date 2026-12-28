import 'support/credential_terminal_fixture.dart';
import 'support/design_capture.dart' show loadCaptureFonts;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/core/review/review_format.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await loadCaptureFonts();
    final fontDirectory = Platform.environment['VAULT_TEST_FONT_DIR'];
    if (fontDirectory == null) return;
    for (final entry in {
      'Roboto': 'Roboto-Regular.ttf',
      'MaterialIcons': 'MaterialIcons-Regular.otf',
    }.entries) {
      final loader = FontLoader(entry.key)
        ..addFont(
          Future.value(
            ByteData.sublistView(
              File('$fontDirectory/${entry.value}').readAsBytesSync(),
            ),
          ),
        );
      await loader.load();
    }
  });

  test('formats exact amounts and escapes control and bidi text', () {
    expect(formatZat(200000), '0.002 TAZ');
    expect(formatZat(1), '0.00000001 TAZ');
    expect(escapeControls('a\n\u202eb\u2066'), r'a\u000a\u202eb\u2066');
  });

  test(
    'capability probe remains available for setup protection checks',
    () async {
      final native = CustodyObservationNative();
      final controller = VaultController(native);
      addTearDown(controller.dispose);

      await controller.probe();

      expect(native.probeCalls, 1);
      expect(
        controller.capability?.preferredRecoveryProfile,
        RecoveryProfile.androidStrongBox,
      );
    },
  );

  test('application settings launcher sends only its fixed version', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    MethodCall? captured;
    messenger.setMockMethodCallHandler(PlatformCapabilityClient.channel, (
      call,
    ) async {
      captured = call;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        PlatformCapabilityClient.channel,
        null,
      ),
    );

    await const PlatformApplicationSettingsClient().open();

    expect(captured?.method, 'openApplicationSettings');
    expect(captured?.arguments, {'version': 1});
  });

  test('application settings launcher bounds platform failures', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      PlatformCapabilityClient.channel,
      (_) async => throw PlatformException(code: 'private_native_detail'),
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        PlatformCapabilityClient.channel,
        null,
      ),
    );

    await expectLater(
      const PlatformApplicationSettingsClient().open(),
      throwsA(
        isA<NativeFailure>().having(
          (failure) => failure.code,
          'code',
          'application_settings_unavailable',
        ),
      ),
    );
  });

  testWidgets('capture product Home for visual inspection', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = VaultController(CustodyObservationNative());
    addTearDown(controller.dispose);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: VaultApp(
          credentialClient: appCredentialClient(),
          passphraseService: PassphraseFake(),
          controller: controller,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final rendered =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final pixels = await rendered.toImage();
      const captureDirectory = String.fromEnvironment(
        'VAULT_CAPTURE_DIRECTORY',
      );
      if (captureDirectory.isNotEmpty) {
        final png = await pixels.toByteData(format: ui.ImageByteFormat.png);
        final destination = File('$captureDirectory/vault-home.png');
        await destination.parent.create(recursive: true);
        await destination.writeAsBytes(png!.buffer.asUint8List());
      }
      pixels.dispose();
    });
    expect(find.text('Scan request'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
