import 'dart:ui' show Tristate;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_icon.dart';
import 'package:vizor_vault/features/scanning/widgets/qr_camera.dart';

import 'support/design_capture.dart';

import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';

const _codec = StandardMethodCodec();

void main() {
  setUpAll(loadCaptureFonts);
  for (final brightness in Brightness.values) {
    for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
      testWidgets(
        '$platform ${brightness.name} exposes a native-confirmed Flashlight toggle',
        (tester) async {
          final viewport = (
            name: '${platform.name}-${brightness.name}',
            size: const Size(393, 852),
            textScale: 1.0,
            brightness: brightness,
          );
          configureCaptureViewport(tester, viewport, safeArea: true);
          final boundary = GlobalKey();
          final semantics = tester.ensureSemantics();
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          final ids = <int>[];
          final calls = <MethodCall>[];
          final decoded = <Map<String, dynamic>>[];
          messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
            call,
          ) async {
            if (call.method == 'create') {
              final id = (call.arguments as Map)['id'] as int;
              ids.add(id);
              messenger.setMockMethodCallHandler(
                MethodChannel('com.keplr.vizor.vault/qr-camera/$id'),
                (call) async {
                  calls.add(call);
                  return null;
                },
              );
            }
            return null;
          });
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
            for (final id in ids) {
              messenger.setMockMethodCallHandler(
                MethodChannel('com.keplr.vizor.vault/qr-camera/$id'),
                null,
              );
            }
            messenger.setMockMethodCallHandler(
              SystemChannels.platform_views,
              null,
            );
          });
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(brightness),
                home: SharedScanPresentation(
                  camera: QrCameraSurface(
                    handle: 'a' * 64,
                    onResult: decoded.add,
                  ),
                  message: 'Receiving request',
                  onCancel: () async {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(ids, hasLength(1));
          expect(find.bySemanticsLabel('Flashlight'), findsNothing);
          Future<void> state({
            required bool available,
            required bool enabled,
            int? viewId,
          }) async {
            await messenger.handlePlatformMessage(
              'com.keplr.vizor.vault/qr-camera/${ids.single}',
              _codec.encodeMethodCall(
                MethodCall('torchState', {
                  'version': 1,
                  'viewId': viewId ?? ids.single,
                  'available': available,
                  'enabled': enabled,
                }),
              ),
              (_) {},
            );
            await tester.pump();
          }

          await state(available: true, enabled: false, viewId: ids.single + 1);
          expect(find.bySemanticsLabel('Flashlight'), findsNothing);
          await state(available: true, enabled: false);
          expect(
            find.bySemanticsLabel('Flashlight').hitTestable(),
            findsOneWidget,
          );
          expect(
            tester.getSize(find.bySemanticsLabel('Flashlight')),
            const Size(48, 48),
          );
          final glyph = find.byWidgetPredicate(
            (widget) =>
                widget is VaultIcon && widget.glyph == VaultGlyph.flashlight,
          );
          expect(tester.getSize(glyph), const Size.square(30));
          expect(
            find.descendant(of: glyph, matching: find.byType(CustomPaint)),
            paints..path(color: Colors.white),
          );
          expect(
            tester
                .getSemantics(find.bySemanticsLabel('Flashlight'))
                .flagsCollection
                .isToggled,
            Tristate.isFalse,
          );
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'flashlight-off',
            viewport: viewport,
            primaryControls: ['Flashlight', 'Cancel scan'],
            evidence: {
              'nativeTorchMetadataFixture': true,
              'physicalLedVerified': false,
            },
          );
          await tester.tap(find.bySemanticsLabel('Flashlight'));
          await tester.pump();
          expect(
            calls.where((c) => c.method == 'setTorch').single.arguments,
            true,
          );
          // An ACK alone must not optimistically select the control.
          expect(
            tester
                .getSemantics(find.bySemanticsLabel('Flashlight'))
                .flagsCollection
                .isToggled,
            Tristate.isFalse,
          );
          await state(available: true, enabled: true);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'flashlight-on',
            viewport: viewport,
            primaryControls: ['Flashlight', 'Cancel scan'],
            evidence: {
              'nativeTorchMetadataFixture': true,
              'physicalLedVerified': false,
            },
          );
          expect(
            tester
                .getSemantics(find.bySemanticsLabel('Flashlight'))
                .flagsCollection
                .isToggled,
            Tristate.isTrue,
          );
          // A focus-only interval (Android notification shade) hides the
          // toggle. Android restores the lit torch's control on return
          // without a new native message; iOS waits for its native republish.
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          await tester.pump();
          expect(find.bySemanticsLabel('Flashlight'), findsNothing);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          if (platform == TargetPlatform.android) {
            expect(
              tester
                  .getSemantics(
                    find.bySemanticsLabel('Flashlight').hitTestable(),
                  )
                  .flagsCollection
                  .isToggled,
              Tristate.isTrue,
            );
          } else {
            expect(find.bySemanticsLabel('Flashlight'), findsNothing);
            await state(available: true, enabled: true);
          }
          await tester.tap(find.bySemanticsLabel('Flashlight'));
          await tester.pump();
          expect(
            calls.where((c) => c.method == 'setTorch').last.arguments,
            false,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          await tester.pump();
          expect(find.bySemanticsLabel('Flashlight'), findsNothing);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await state(available: true, enabled: false);
          expect(
            find.bySemanticsLabel('Flashlight').hitTestable(),
            findsOneWidget,
          );
          await state(available: false, enabled: false);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'flashlight-unavailable',
            viewport: viewport,
            primaryControls: ['Cancel scan'],
            evidence: {
              'nativeTorchMetadataFixture': true,
              'physicalLedVerified': false,
            },
          );
          expect(find.bySemanticsLabel('Flashlight'), findsNothing);
          expect(decoded, isEmpty);
          expect(ids, hasLength(1));
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          expect(calls.where((c) => c.method == 'stop'), hasLength(1));
          semantics.dispose();
        },
        variant: TargetPlatformVariant({platform}),
      );
    }
  }
}
