import 'support/design_capture.dart' show loadCaptureFonts;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/review.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/main.dart';
import 'package:vault/ui/copy/model_copy.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/request_fakes.dart';

Map<String, dynamic> nativeReview({String? handle}) {
  return requestReviewFixture(handle ?? List.filled(64, 'a').join());
}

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

  test(
    'review uses exact integer amounts and escapes control and bidi text',
    () {
      final response = nativeReview();
      final review = TransactionReview.fromNative(response);
      expect(review.external['amount_zat'], 200000);
      expect(formatZat(200000), '0.002 TAZ');
      expect(formatZat(1), '0.00000001 TAZ');
      expect(escapeControls('a\n\u202eb\u2066'), r'a\u000a\u202eb\u2066');
      expect(review.memoHex.length, 1024);
      expect(review.memoText, 'Seal G1 synthetic external memo');
      expect(
        () => review.external['address'] = 'changed',
        throwsUnsupportedError,
      );
    },
  );

  test('review accepts the NU7 consensus branch', () {
    final response = nativeReview();
    final fields = response['review'] as Map<String, dynamic>;
    fields['consensus_branch_id'] = 0x77190ad9;
    final review = TransactionReview.fromNative(response);
    expect(review.fields['consensus_branch_id'], 0x77190ad9);
  });

  test('review rejects old and unknown consensus branches', () {
    for (final branch in [0x5437f330, 0x01020304]) {
      final response = nativeReview();
      final fields = response['review'] as Map<String, dynamic>;
      fields['consensus_branch_id'] = branch;
      expect(
        () => TransactionReview.fromNative(response),
        throwsFormatException,
      );
    }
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
    messenger.setMockMethodCallHandler(PlatformNativeService.channel, (
      call,
    ) async {
      captured = call;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        PlatformNativeService.channel,
        null,
      ),
    );

    await const PlatformApplicationSettingsService().open();

    expect(captured?.method, 'openApplicationSettings');
    expect(captured?.arguments, {'version': 1});
  });

  test('application settings launcher bounds platform failures', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      PlatformNativeService.channel,
      (_) async => throw PlatformException(code: 'private_native_detail'),
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        PlatformNativeService.channel,
        null,
      ),
    );

    await expectLater(
      const PlatformApplicationSettingsService().open(),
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
      final png = await pixels.toByteData(format: ui.ImageByteFormat.png);
      const captureDirectory = String.fromEnvironment(
        'VAULT_CAPTURE_DIRECTORY',
      );
      if (captureDirectory.isNotEmpty) {
        final destination = File('$captureDirectory/vault-home.png');
        await destination.parent.create(recursive: true);
        await destination.writeAsBytes(png!.buffer.asUint8List());
      }
      pixels.dispose();
    });
    expect(find.text('Scan Request'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
