import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/main.dart';
import 'package:seal/ui/seal_controller.dart';

Map<String, dynamic> _review() {
  final manifest = jsonDecode(
    File('../fixtures/ordinary-send/manifest.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  return {
    'ok': true,
    'handle': List.filled(64, 'a').join(),
    'review': jsonDecode(
      File('../fixtures/ordinary-send/review.json').readAsStringSync(),
    ),
    'reviewHash': manifest['review_hash'],
    'requestDigest': manifest['request_digest'],
    'effectHash': manifest['effect_hash'],
  };
}

class ProductNative implements NativeService {
  ProductNative({Map<String, dynamic>? observation})
    : observation =
          observation ??
          {
            'platform': 'android',
            'status': 'available',
            'physicalValidation': false,
            'details': [
              'Capability probes do not establish supported custody.',
            ],
            'profiles': [
              {
                'id': 'android-strongbox',
                'status': 'available',
                'securityLevel': 'strongbox',
                'hardwareAuthentication': true,
                'reason': 'The disposable key matched the requested prototype profile.',
              },
            ],
          };

  final Map<String, dynamic> observation;
  final calls = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> call(Map<String, dynamic> command) async {
    calls.add(command);
    if (command['op'] == 'open') return _review();
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> probe() async => observation;
}

class DelayedResetNative extends ProductNative {
  final resetStarted = Completer<void>();
  final releaseReset = Completer<void>();

  @override
  Future<Map<String, dynamic>> call(Map<String, dynamic> command) async {
    if (command['op'] == 'reset') {
      if (!resetStarted.isCompleted) resetStarted.complete();
      await releaseReset.future;
      return {'ok': true};
    }
    return super.call(command);
  }
}

SealController _controller(ProductNative native) => SealController(
  native,
  fixtureLoader: () async => {'account': '00', 'request': '00'},
);

Future<void> _reachProtection(WidgetTester tester) async {
  await tester.tap(find.text('Get started'));
  await tester.pumpAndSettle();
  expect(find.text('Prepare this phone'), findsOneWidget);
  await tester.scrollUntilVisible(find.text('Check device protection'), 200);
  expect(
    tester
        .widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Check device protection'),
        )
        .onPressed,
    isNotNull,
  );
  await tester.tap(find.text('Check device protection'));
  await tester.pump();
  expect(
    find.text('Confirm this preparation step to continue.'),
    findsOneWidget,
  );
  expect(
    tester
        .widget<CheckboxListTile>(find.byType(CheckboxListTile).first)
        .focusNode!
        .hasFocus,
    isTrue,
  );
  for (final title in [
    'Use a dedicated phone',
    'Install current OS updates',
    'Turn off radios',
    'Prepare a private space',
  ]) {
    await tester.scrollUntilVisible(find.text(title), 160);
    await tester.tap(
      find.ancestor(
        of: find.text(title),
        matching: find.byType(CheckboxListTile),
      ),
    );
    await tester.pump();
  }
  await tester.scrollUntilVisible(find.text('Check device protection'), 200);
  await tester.tap(find.text('Check device protection'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'available primitive observation still leaves custody actions disabled',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final native = ProductNative();
      final controller = _controller(native);
      addTearDown(() async {
        await controller.cancel();
        controller.dispose();
      });

      await tester.pumpWidget(SealApp(controller: controller));
      await _reachProtection(tester);
      await tester.tap(find.text('Inspect protection'));
      await tester.pumpAndSettle();

      expect(find.text('Hardware protection found'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Secure vault not available'),
        200,
      );
      expect(find.text('Secure vault not available'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Open limited preview'), 200);
      await tester.tap(find.text('Open limited preview'));
      await tester.pumpAndSettle();

      expect(find.text('Signing is unavailable'), findsOneWidget);
      expect(
        tester
            .widget<ListTile>(
              find.ancestor(
                of: find.text('Scan signing request'),
                matching: find.byType(ListTile),
              ),
            )
            .enabled,
        isFalse,
      );
      expect(find.text('No account exists on this phone'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Open synthetic review'), 200);
      await tester.tap(find.text('Open synthetic review'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Test fixture only.'), findsOneWidget);
      expect(find.text('Load synthetic signing request'), findsOneWidget);
      await tester.tap(find.text('Load synthetic signing request'));
      await tester.pumpAndSettle();
      await tester.dragUntilVisible(
        find.text('Signing unavailable'),
        find.byType(ListView),
        const Offset(0, -200),
      );
      expect(find.text('Signing unavailable'), findsOneWidget);
      await tester.tap(find.byTooltip('Back to preview'));
      await tester.pumpAndSettle();
      expect(find.text('Signing is unavailable'), findsOneWidget);
      expect(controller.review, isNull);
      await controller.cancel();
    },
  );

  testWidgets('malformed native observation is visible and fails closed', (
    tester,
  ) async {
    final native = ProductNative(
      observation: {
        'platform': 'android',
        'status': 'available',
        'physicalValidation': false,
        'profiles': <Object>[],
      },
    );
    final controller = _controller(native);
    addTearDown(() async {
      await controller.cancel();
      controller.dispose();
    });
    await tester.pumpWidget(SealApp(controller: controller));
    await _reachProtection(tester);
    await tester.tap(find.text('Inspect protection'));
    await tester.pumpAndSettle();

    expect(
      find.text('Protection result could not be verified'),
      findsOneWidget,
    );
    expect(controller.capability!.custodyEligible, isFalse);
    await controller.cancel();
  });

  testWidgets('setup and limited preview preserve their back path', (
    tester,
  ) async {
    final controller = _controller(ProductNative());
    addTearDown(() async {
      await controller.cancel();
      controller.dispose();
    });
    await tester.pumpWidget(SealApp(controller: controller));
    await tester.tap(find.text('Get started'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Get started'), findsOneWidget);

    await _reachProtection(tester);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Prepare this phone'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Check device protection'), 200);
    await tester.tap(find.text('Check device protection'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Inspect protection'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Open limited preview'), 200);
    await tester.tap(find.text('Open limited preview'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Device protection'), findsOneWidget);
  });

  testWidgets('unmount ignores a delayed synthetic-review reset completion', (
    tester,
  ) async {
    final native = DelayedResetNative();
    final controller = _controller(native);
    addTearDown(() {
      if (!native.releaseReset.isCompleted) native.releaseReset.complete();
      controller.dispose();
    });

    await tester.pumpWidget(
      SealApp(controller: controller, startInSyntheticReview: true),
    );
    await tester.tap(find.byTooltip('Back to preview'));
    await native.resetStarted.future;
    await tester.pumpWidget(const SizedBox.shrink());
    native.releaseReset.complete();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });
}
