import 'support/credential_terminal_fixture.dart';

import 'dart:convert';

import 'package:vizor_vault/core/design/motion/shaker.dart';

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
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/core/native/native_client.dart';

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
    final owners = <String>[];
    element.visitAncestorElements((ancestor) {
      owners.add(ancestor.widget.runtimeType.toString());
      return owners.length < 4;
    });
    expect((element.widget as Opacity).opacity, 1, reason: owners.join(' > '));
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

  for (final navigation in [false, true]) {
    testWidgets(
      'shake stays still with accessibleNavigation=$navigation or disabled animations',
      (tester) async {
        final key = GlobalKey<ShakerState>();
        const target = SizedBox.square(dimension: 20);
        Widget build(int trigger) => MediaQuery(
          data: MediaQueryData(
            disableAnimations: !navigation,
            accessibleNavigation: navigation,
          ),
          child: Center(
            child: Shaker(key: key, trigger: trigger, child: target),
          ),
        );
        await tester.pumpWidget(build(0));
        final origin = tester.getCenter(find.byWidget(target));
        key.currentState!.shake();
        await tester.pumpWidget(build(1));
        await tester.pump(const Duration(milliseconds: 32));
        expect(tester.getCenter(find.byWidget(target)), origin);
        expect(tester.hasRunningAnimations, isFalse);
      },
    );
  }
  for (final brightness in Brightness.values) {
    for (final reduced in [false, true]) {
      for (final action in [
        VaultSemanticIds.actionScanRequest,
        VaultSemanticIds.homeShowMyAddress,
      ]) {
        testWidgets(
          '${brightness.name} reduced=$reduced $action keeps the source stationary on entry and Home stationary on exit',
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
            final service = RecordingUnifiedScanService();
            final account = RecordingAccountService();
            if (action == VaultSemanticIds.homeShowMyAddress) {
              account.onReceiveAddressReveal = () async =>
                  throw const NativeFailure('vault_busy');
            }
            var mounts = 0;
            await tester.pumpWidget(
              VaultApp(
                credentialClient: appCredentialClient(),
                controller: signer,
                connectionStateService: ConnectionFake(),
                accountService: account,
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
            final receive = vaultControl(VaultSemanticIds.screenReceiveAddress);
            final check = vaultControl(
              VaultSemanticIds.homeCheckReceiveAddress,
            );
            final fromReceive = action == VaultSemanticIds.homeShowMyAddress;
            late Rect checkRect;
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
                  if (find.byType(HomeScreen).evaluate().isNotEmpty)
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

            void stationaryEntry() {
              if (!fromReceive || reduced) {
                stationaryHome();
                return;
              }
              expect(find.byType(HomeScreen), findsNothing);
              expect(receive, findsOneWidget);
              expect(tester.getRect(check), checkRect);
              expect(check.hitTestable(), findsNothing);
              _opaque(tester, receive);
            }

            await tester.tap(control);
            if (fromReceive) {
              await tester.pumpAndSettle();
              checkRect = tester.getRect(check);
              await tester.tap(check);
            }
            await tester.pump();
            await tester.pump(); // Start the card's first animation tick.
            expect(app.stage, AppStage.unifiedScan);
            stationaryEntry();
            expect(mounts, reduced ? 1 : 0);
            final card = find.byKey(const ValueKey('scan-modal-card'));
            final initialCard = tester.getRect(card);
            expect(opacity('scan-card-opacity'), reduced ? 1 : 0);
            expect(opacity('scan-card-scrim'), reduced ? 1 : 0);
            var previousCardOpacity = 0.0;
            frame('open', 0);
            final entryMs = VaultMotion.page.inMilliseconds;
            for (var ms = 16; !reduced && ms < entryMs; ms += 16) {
              await tester.pump(const Duration(milliseconds: 16));
              stationaryEntry();
              expect(mounts, 0, reason: 'camera before card arrived at $ms ms');
              final current = tester.getRect(card);
              expect(current, initialCard);
              expect(
                opacity('scan-card-opacity'),
                greaterThan(previousCardOpacity),
              );
              expect(opacity('scan-card-scrim'), opacity('scan-card-opacity'));
              expect(
                opacity('scan-card-opacity'),
                closeTo(VaultMotion.easeInOut.transform(ms / entryMs), 0.001),
              );
              previousCardOpacity = opacity('scan-card-opacity');
              frame('open', ms);
            }
            await tester.pump(
              Duration(milliseconds: reduced ? 0 : entryMs % 16),
            );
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
            frame('open', reduced ? 0 : entryMs);
            expect(arrivedCard, initialCard);
            _opaque(tester, find.byKey(const ValueKey('motion-test-camera')));
            await tester.pump(const Duration(milliseconds: 1));

            if (action == VaultSemanticIds.actionScanRequest) {
              await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
              // A second request before the closing frame cannot cancel twice
              // or restart the presentation deadline.
              await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
            } else {
              await tester.binding.handlePopRoute();
              await tester.pump();
              expect(app.stage, AppStage.unifiedScan);
              await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
            }
            await tester.pump();
            if (reduced) {
              for (var i = 0; i < 10 && card.evaluate().isNotEmpty; i++) {
                await tester.pump();
              }
              expect(
                find.byKey(const ValueKey('motion-test-camera')),
                findsNothing,
              );
            } else {
              final closingAnimation = tester
                  .widget<FadeTransition>(
                    find.byKey(const ValueKey('scan-card-opacity')),
                  )
                  .opacity;
              // The address path also retires its selected owner. Wait for that
              // hidden ACK at the same clock time before measuring the fade.
              for (
                var tick = 0;
                tick < 10 && closingAnimation.status != AnimationStatus.reverse;
                tick++
              ) {
                await tester.pump();
              }
              expect(closingAnimation.status, AnimationStatus.reverse);
              await tester.pump(); // Start the fade after the hidden-frame ACK.
              expect(service.cancellations, hasLength(1));
              expect(
                find.byKey(const ValueKey('motion-test-camera')),
                findsNothing,
              );
              final closingCard = tester.getRect(card);
              previousCardOpacity = 1;
              for (var ms = 0; ms < 200; ms += 16) {
                stationaryHome();
                expect(card, findsOneWidget);
                expect(tester.getRect(card), closingCard);
                final cardOpacity = opacity('scan-card-opacity');
                final scrimOpacity = opacity('scan-card-scrim');
                expect(cardOpacity, lessThanOrEqualTo(previousCardOpacity));
                expect(scrimOpacity, cardOpacity);
                expect(
                  cardOpacity,
                  closeTo(Curves.easeOut.transform(1 - ms / 200), 0.001),
                );
                previousCardOpacity = cardOpacity;
                frame('close', ms);
                expect(
                  find.byKey(const ValueKey('motion-test-camera')),
                  findsNothing,
                );
                await tester.pump(Duration(milliseconds: ms == 192 ? 8 : 16));
              }
              expect(opacity('scan-card-opacity'), 0);
              expect(opacity('scan-card-scrim'), 0);
              // Flutter settles a finite animation on the first tick after its
              // duration, once the final transparent frame has been rendered.
              await tester.pump(const Duration(milliseconds: 1));
            }
            stationaryHome();
            expect(app.stage, AppStage.shell);
            expect(card, findsNothing);
            expect(mounts, 1);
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
