import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/unified_scan_fakes.dart';
import 'support/vault_semantic_finders.dart';

void _opaque(WidgetTester tester, Finder target) {
  for (final element
      in find.ancestor(of: target, matching: find.byType(Opacity)).evaluate()) {
    expect((element.widget as Opacity).opacity, 1);
  }
  for (final element
      in find
          .ancestor(of: target, matching: find.byType(FadeTransition))
          .evaluate()) {
    expect((element.widget as FadeTransition).opacity.value, 1);
  }
}

class _CameraProbe extends StatefulWidget {
  const _CameraProbe(this.onMount);
  final VoidCallback onMount;
  @override
  State<_CameraProbe> createState() => _CameraProbeState();
}

class _CameraProbeState extends State<_CameraProbe> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) => const ColoredBox(
    key: ValueKey('motion-test-camera'),
    color: Colors.blueGrey,
  );
}

void main() {
  setUpAll(loadCaptureFonts);
  setUp(
    () => TestWidgetsFlutterBinding.ensureInitialized()
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  for (final brightness in Brightness.values) {
    for (final reduced in [false, true]) {
      for (final action in [
        VaultSemanticIds.actionScanRequest,
        VaultSemanticIds.homeShowMyAddress,
      ]) {
        testWidgets(
          '${brightness.name} reduced=$reduced $action keeps Home stationary through open and close',
          (tester) async {
            tester.view.physicalSize = const Size(390, 844);
            tester.view.devicePixelRatio = 1;
            tester.platformDispatcher.platformBrightnessTestValue = brightness;
            tester.platformDispatcher.accessibilityFeaturesTestValue =
                FakeAccessibilityFeatures(disableAnimations: reduced);
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            addTearDown(
              tester.platformDispatcher.clearPlatformBrightnessTestValue,
            );
            addTearDown(
              tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
            );
            final signer = VaultController(CustodyObservationNative());
            final service = RecordingUnifiedScanService(timed: false);
            var mounts = 0;
            await tester.pumpWidget(
              VaultApp(
                controller: signer,
                connectionStateService: ConnectionFake(),
                accountService: RecordingAccountService(),
                passphraseService: PassphraseFake(),
                vaultService: MemoryVaultService(
                  state: VaultState.locked,
                  profile: RecoveryProfile.androidStrongBox.wireId,
                ),
                unifiedScanService: service,
                unifiedCameraService: RequestCamera(),
                cameraBuilder: (_, _) => _CameraProbe(() => mounts++),
              ),
            );
            await tester.pumpAndSettle();
            final app = tester
                .widget<ProductShell>(find.byType(ProductShell))
                .controller;
            final control = vaultControl(action);
            await tester.ensureVisible(control);
            await tester.pumpAndSettle();
            final targets = [
              vaultControl(VaultSemanticIds.actionScanRequest),
              vaultControl(VaultSemanticIds.homeConnectWallet),
              vaultControl(VaultSemanticIds.homeShowMyAddress),
            ];
            final rectangles = targets.map(tester.getRect).toList();
            final frames = <Map<String, Object>>[];
            double opacity(String key) => tester
                .widget<FadeTransition>(find.byKey(ValueKey(key)))
                .opacity
                .value;
            void frame(String phase, int ms) {
              frames.add({
                'phase': phase,
                'ms': ms,
                'home': [
                  for (final target in targets)
                    [
                      tester.getRect(target).left,
                      tester.getRect(target).top,
                      tester.getRect(target).width,
                      tester.getRect(target).height,
                    ],
                ],
                'cardOpacity': opacity('scan-card-opacity'),
                'scrimOpacity': opacity('scan-card-scrim'),
                'cardTop': tester
                    .getTopLeft(find.byKey(const ValueKey('scan-modal-card')))
                    .dy,
                'cameraMounts': mounts,
              });
            }

            void stationaryHome() {
              expect(find.byType(HomeScreen), findsOneWidget);
              for (var index = 0; index < targets.length; index++) {
                expect(tester.getRect(targets[index]), rectangles[index]);
                _opaque(tester, targets[index]);
              }
            }

            await tester.tap(control);
            if (action == VaultSemanticIds.homeShowMyAddress) {
              await tester.pumpAndSettle();
              await tester.tap(
                vaultControl(VaultSemanticIds.homeCheckReceiveAddress),
              );
            }
            await tester.pump();
            await tester.pump(); // Start the card's first animation tick.
            expect(app.stage, AppStage.unifiedScan);
            stationaryHome();
            expect(mounts, 0);
            final card = find.byKey(const ValueKey('scan-modal-card'));
            final initialCard = tester.getRect(card);
            expect(opacity('scan-card-opacity'), 0);
            expect(opacity('scan-card-scrim'), 0);
            var previousCardOpacity = 0.0;
            var previousCardTop = initialCard.top;
            frame('open', 0);
            for (var ms = 16; ms < 220; ms += 16) {
              await tester.pump(const Duration(milliseconds: 16));
              stationaryHome();
              expect(mounts, 0, reason: 'camera before card arrived at $ms ms');
              final current = tester.getRect(card);
              expect(current.size, initialCard.size);
              expect(
                opacity('scan-card-opacity'),
                greaterThan(previousCardOpacity),
              );
              expect(opacity('scan-card-scrim'), opacity('scan-card-opacity'));
              expect(current.top, lessThanOrEqualTo(previousCardTop));
              previousCardOpacity = opacity('scan-card-opacity');
              previousCardTop = current.top;
              if (reduced) expect(current, initialCard);
              frame('open', ms);
            }
            await tester.pump(const Duration(milliseconds: 12));
            stationaryHome();
            final animation = tester
                .widget<FadeTransition>(
                  find.byKey(const ValueKey('scan-card-opacity')),
                )
                .opacity;
            expect(
              mounts,
              1,
              reason: 'card ${animation.value} ${animation.status}',
            );
            final arrivedCard = tester.getRect(card);
            frame('open', 220);
            expect(arrivedCard.size, initialCard.size);
            expect(initialCard.top - arrivedCard.top, reduced ? 0 : 16);
            _opaque(tester, find.byKey(const ValueKey('motion-test-camera')));

            if (action == VaultSemanticIds.actionScanRequest) {
              await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
              // A second request before the closing frame cannot cancel twice
              // or restart the presentation deadline.
              await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
            } else {
              await tester.binding.handlePopRoute();
            }
            await tester.pump();
            expect(service.cancellations, hasLength(1));
            expect(
              find.byKey(const ValueKey('motion-test-camera')),
              findsNothing,
            );
            final closingCard = tester.getRect(card);
            previousCardOpacity = 1;
            previousCardTop = closingCard.top;
            var sawScrimOnly = false;
            for (var ms = 0; ms < 440; ms += 16) {
              stationaryHome();
              if (card.evaluate().isNotEmpty) {
                final current = tester.getRect(card);
                expect(current.size, arrivedCard.size);
                if (reduced) expect(current, closingCard);
                final cardOpacity = opacity('scan-card-opacity');
                final scrimOpacity = opacity('scan-card-scrim');
                expect(cardOpacity, lessThanOrEqualTo(previousCardOpacity));
                expect(current.top, greaterThanOrEqualTo(previousCardTop));
                if (cardOpacity > 0) expect(scrimOpacity, 1);
                if (cardOpacity == 0 && scrimOpacity > 0 && scrimOpacity < 1) {
                  sawScrimOnly = true;
                }
                previousCardOpacity = cardOpacity;
                previousCardTop = current.top;
                frame('close', ms);
              }
              expect(
                find.byKey(const ValueKey('motion-test-camera')),
                findsNothing,
              );
              await tester.pump(const Duration(milliseconds: 16));
            }
            await tester.pumpAndSettle();
            stationaryHome();
            expect(app.stage, AppStage.shell);
            expect(card, findsNothing);
            expect(mounts, 1);
            expect(sawScrimOnly, isTrue);
            expect(service.cancellations, hasLength(1));
            expect(tester.takeException(), isNull);
            if (Platform.environment['VAULT_SCAN_MOTION_CAPTURE_DIR']
                case final output?) {
              final name =
                  '${brightness.name}-${reduced ? 'reduced' : 'normal'}-${action == VaultSemanticIds.actionScanRequest ? 'scan' : 'address'}';
              await tester.runAsync(() async {
                final directory = Directory(output);
                await directory.create(recursive: true);
                await File('${directory.path}/$name.json').writeAsString(
                  const JsonEncoder.withIndent('  ').convert(frames),
                );
              });
            }
            await tester.pumpWidget(const SizedBox.shrink());
            signer.dispose();
            await service.dispose();
          },
        );
      }
    }
  }
}
