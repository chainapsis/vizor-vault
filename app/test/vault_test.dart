import 'package:vault/ui/copy/model_copy.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/capability.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/review.dart';
import 'package:vault/main.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/request_fakes.dart';

import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/passphrase_fakes.dart';

Map<String, dynamic> nativeReview({String? handle}) {
  return requestReviewFixture(handle ?? List.filled(64, 'a').join());
}

class FakeNative implements NativeService {
  final calls = <Map<String, dynamic>>[];
  final opens = <Completer<Map<String, dynamic>>>[];
  bool delayOpen = false;
  Map<String, dynamic> Function()? onOpen;

  @override
  Future<Map<String, dynamic>> call(Map<String, dynamic> command) async {
    calls.add(command);
    if (command['op'] == 'open') {
      if (delayOpen) {
        final result = Completer<Map<String, dynamic>>();
        opens.add(result);
        return result.future;
      }
      return onOpen?.call() ?? nativeReview();
    }
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> probe() async => {
    'platform': 'android',
    'status': 'unverified',
    'physicalValidation': false,
    'details': ['Hardware protection is unavailable.'],
    'profiles': [
      {
        'id': 'android-strongbox',
        'status': 'unsupported',
        'securityLevel': 'unverified',
        'hardwareAuthentication': false,
        'reason': 'StrongBox Keystore is unavailable.',
      },
      {
        'id': 'android-tee',
        'status': 'unverified',
        'securityLevel': 'unverified',
        'hardwareAuthentication': false,
        'reason': 'The disposable Keystore probe did not run.',
      },
    ],
  };
}

VaultController controllerFor(FakeNative native) => VaultController(
  native,
  fixtureLoader: () async => {'account': '00', 'request': '00'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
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
      expect(formatZat(200000), '0.002 ZEC');
      expect(formatZat(1), '0.00000001 ZEC');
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

  test('one pending review and cancellation discard its state', () async {
    final native = FakeNative();
    final controller = controllerFor(native);
    addTearDown(controller.dispose);
    await controller.loadRequest();
    expect(controller.review, isNotNull);
    await controller.loadRequest();
    expect(native.calls.where((c) => c['op'] == 'open').length, 1);
    await controller.cancel();
    expect(controller.review, isNull);
    expect(native.calls.last, {'op': 'reset'});
    await controller.probe();
    expect(controller.capability!.reportValid, isTrue);
    expect(controller.capability!.status, CapabilityStatus.unverified);
    expect(controller.capability!.physicalValidation, isFalse);
  });

  test(
    'background drops a late open result and cancels its exact handle',
    () async {
      final native = FakeNative()..delayOpen = true;
      final controller = controllerFor(native);
      addTearDown(controller.dispose);
      final opening = controller.loadRequest();
      await Future<void>.delayed(Duration.zero);
      expect(native.opens.length, 1);
      await controller.cancel(background: true);
      native.opens.single.complete(nativeReview());
      await opening;
      expect(controller.covered, isTrue);
      expect(controller.review, isNull);
      expect(native.calls.last, {
        'op': 'cancel',
        'handle': List.filled(64, 'a').join(),
      });
    },
  );

  test('late old callback cannot replace a newer review', () async {
    final native = FakeNative()..delayOpen = true;
    final controller = controllerFor(native);
    addTearDown(controller.dispose);
    final old = controller.loadRequest();
    await Future<void>.delayed(Duration.zero);
    await controller.cancel();
    final current = controller.loadRequest();
    await Future<void>.delayed(Duration.zero);
    final newHandle = List.filled(64, 'b').join();
    native.opens[1].complete(nativeReview(handle: newHandle));
    await current;
    native.opens[0].complete(nativeReview());
    await old;
    expect(controller.review!.handle, newHandle);
    expect(native.calls.last['handle'], isNot(newHandle));
  });

  test('platform channel exposes only bounded non-secret commands', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final captured = <Map<String, dynamic>>[];
    messenger.setMockMethodCallHandler(PlatformNativeService.channel, (
      call,
    ) async {
      expect(call.method, 'nativeCall');
      final command = jsonDecode(
        utf8.decode(call.arguments as Uint8List),
      ) as Map<String, dynamic>;
      captured.add(command);
      return Uint8List.fromList(utf8.encode(jsonEncode({'ok': true})));
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        PlatformNativeService.channel,
        null,
      ),
    );
    final service = PlatformNativeService();
    await service.call({'op': 'reset'});
    expect(captured, [
      {'op': 'reset'},
    ]);
    await expectLater(
      service.call({'op': 'open', 'request': 'x' * (256 * 1024)}),
      throwsA(isA<NativeFailure>()),
    );
    expect(captured.length, 1);
  });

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

  testWidgets('native response latency does not extend the review deadline', (
    tester,
  ) async {
    final native = FakeNative()..delayOpen = true;
    final controller = controllerFor(native);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      VaultApp(
        passphraseService: PassphraseFake(),
        controller: controller,
        startInSyntheticReview: true,
      ),
    );
    final opening = controller.loadRequest();
    await tester.pump();
    expect(native.opens.length, 1);
    await tester.pump(const Duration(seconds: 119));
    native.opens.single.complete({
      ...nativeReview(),
      'lifetime': {'kind': 'timed', 'remainingMs': 1000},
    });
    await opening;
    expect(controller.review, isNotNull);
    await tester.pump(const Duration(seconds: 1));
    expect(controller.review, isNull);
  });

  testWidgets('timeout and app background clear the visible review', (
    tester,
  ) async {
    final controller = controllerFor(FakeNative());
    addTearDown(controller.dispose);
    await controller.loadRequest();
    await tester.pumpWidget(
      VaultApp(
        passphraseService: PassphraseFake(),
        controller: controller,
        startInSyntheticReview: true,
      ),
    );
    await tester.pump(const Duration(seconds: 120));
    expect(controller.review, isNull);
    await controller.loadRequest();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.text('Review hidden'), findsOneWidget);
    expect(controller.review, isNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('Load synthetic signing request'), findsOneWidget);
  });

  testWidgets(
    'full review remains inspectable at a narrow large-text viewport',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = controllerFor(FakeNative());
      addTearDown(controller.dispose);
      await controller.loadRequest();
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        VaultApp(
          passphraseService: PassphraseFake(),
          controller: controller,
          startInSyntheticReview: true,
        ),
      );
      expect(
        MediaQuery.textScalerOf(tester.element(find.byType(ListView)))
            .scale(10),
        20,
      );
      final amount = find.byKey(const ValueKey('review-amount'));
      expect(
        find.descendant(
          of: amount,
          matching: find.byType(SingleChildScrollView),
        ),
        findsNothing,
      );
      for (final key in [
        'review-amount-whole',
        'review-amount-fraction',
        'review-amount-unit',
      ]) {
        final rect = tester.getRect(find.byKey(ValueKey(key)));
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(tester.view.physicalSize.width));
        expect(rect.bottom, lessThanOrEqualTo(tester.view.physicalSize.height));
      }
      expect(find.text('0.'), findsOneWidget);
      expect(find.text('002'), findsOneWidget);
      expect(find.text('ZEC'), findsOneWidget);
      expect(find.bySemanticsLabel('0.002 ZEC'), findsOneWidget);
      final address = controller.review!.external['address'] as String;
      await tester.dragUntilVisible(
        find.text(address),
        find.byType(ListView),
        const Offset(0, -200),
      );
      expect(find.text(address), findsOneWidget);
      await tester.dragUntilVisible(
        find.text('0.0001 ZEC'),
        find.byType(ListView),
        const Offset(0, -200),
      );
      expect(find.text('0.0001 ZEC'), findsOneWidget);
      await tester.dragUntilVisible(
        vaultControl(VaultSemanticIds.reviewMemoExpand),
        find.byType(ListView),
        const Offset(0, -200),
      );
      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.reviewMemoExpand),
      );
      await tester.pumpAndSettle();
      await tester.tap(vaultControl(VaultSemanticIds.reviewMemoExpand));
      await tester.pumpAndSettle();
      await tester.dragUntilVisible(
        find.text(controller.review!.memoHex),
        find.byType(ListView),
        const Offset(0, -200),
      );
      expect(find.text(controller.review!.memoHex), findsOneWidget);
      expect(tester.takeException(), isNull);
      await controller.cancel();
      await tester.pump();
    },
  );

  testWidgets('whole ZEC amount keeps the canonical value without a decimal', (
    tester,
  ) async {
    final native = FakeNative()
      ..onOpen = () {
        final response =
            jsonDecode(jsonEncode(nativeReview())) as Map<String, dynamic>;
        final review = response['review'] as Map<String, dynamic>;
        final external = review['external'] as Map<String, dynamic>;
        final change = review['change'] as Map<String, dynamic>;
        final input = (review['inputs'] as List).single as Map<String, dynamic>;
        external['amount_zat'] = 100000000;
        input['value_zat'] =
            100000000 +
            (change['amount_zat'] as int) +
            (review['fee_zat'] as int);
        return response;
      };
    final controller = controllerFor(native);
    addTearDown(controller.dispose);
    await controller.loadRequest();

    await tester.pumpWidget(
      VaultApp(
        passphraseService: PassphraseFake(),
        controller: controller,
        startInSyntheticReview: true,
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.bySemanticsLabel('1 ZEC'), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('review-amount-whole')))
          .data,
      '1',
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('review-amount-fraction')))
          .data,
      isEmpty,
    );
    expect(find.text('ZEC'), findsOneWidget);
    await controller.cancel();
    await tester.pump();
  });

  testWidgets('capture prototype home for visual inspection', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = controllerFor(FakeNative());
    addTearDown(controller.dispose);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: VaultApp(
          passphraseService: PassphraseFake(),
          controller: controller,
          vaultService: MemoryVaultService(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final rendered =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final pixels = await rendered.toImage();
      final png = await pixels.toByteData(format: ui.ImageByteFormat.png);
      final destination = File('../artifacts/vault-home.png');
      await destination.parent.create(recursive: true);
      await destination.writeAsBytes(png!.buffer.asUint8List());
      pixels.dispose();
    });
    expect(tester.takeException(), isNull);
  });
}
