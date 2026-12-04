import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/navigation/vault_entry_transition.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/setup/model/setup_lock_options.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/account_name_fakes.dart';
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

Future<void> _flush() => Future<void>.delayed(Duration.zero);

Future<void> _paint(WidgetTester tester) async {
  await tester.runAsync(_flush);
  await tester.pump();
  await tester.runAsync(_flush);
  await tester.pump();
  await tester.runAsync(_flush);
}

Future<Object?> _entryEvent(int epoch) {
  const codec = StandardMethodCodec();
  final reply = Completer<Object?>();
  unawaited(
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          'com.keplr.vizor.vault/native',
          codec.encodeMethodCall(
            MethodCall('walletEntryPresentation', {
              'version': 2,
              'epoch': epoch,
              'revision': 1,
              'surface': 'home',
            }),
          ),
          (value) => reply.complete(
            value == null ? null : codec.decodeEnvelope(value),
          ),
        ),
  );
  return reply.future;
}

void main() {
  for (final config in [
    (inactive: false, event: false, interruptReveal: false),
    (inactive: true, event: false, interruptReveal: false),
    (inactive: false, event: true, interruptReveal: false),
    (inactive: false, event: true, interruptReveal: true),
  ]) {
    final inactiveReturn = config.inactive;
    testWidgets(
      'Android-like PIN restore reaches Home ${config.event ? 'with entry event and binding lifecycle ${config.interruptReveal ? 'during reveal' : 'before result'}' : 'without an entry event ${inactiveReturn ? 'after inactive return' : 'while resumed'}'}',
      (tester) async {
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final signer = VaultController(CustodyObservationNative());
        final recovery = RecordingRecoveryService();
        final completion = Completer<RecoveryOutcome>();
        final openedReply = Completer<Map<String, dynamic>>();
        var restored = false;
        var inspections = 0;
        final inventoryStates = <String>[];
        final entryEvents = <WalletEntryPresentation>[];
        // Keep the real, sole incoming channel handler and the app's default
        // event subscription. Baseline cases emit no entry event.
        final eventSubscription = PlatformPrivacyEventClient
            .instance
            .walletEntryPresentations
            .listen(entryEvents.add);
        const channel = MethodChannel('com.keplr.vizor.vault/native');
        final messenger = tester.binding.defaultBinaryMessenger;
        Map<String, dynamic> inventory() => {
          'version': 1,
          'state': restored ? 'locked' : 'empty',
          if (restored) 'profile': RecoveryProfile.androidStrongBox.wireId,
          'recoveryEligible': restored,
        };
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'networkState':
              return {
                'version': 1,
                'network': signerNetworkState.network,
                'epoch': signerNetworkState.epoch + 1,
              };
            case 'vaultInventory':
              expect(call.arguments, isNull);
              inventoryStates.add(restored ? 'locked' : 'empty');
              return inventory();
            case 'vaultInspect':
              expect(call.arguments, {'version': 2});
              expect(restored, isTrue);
              inspections++;
              return openedReply.future;
            case 'vaultCapacityReached':
              return false;
            case 'walletSelectionSession':
              return {'version': 1, 'session': '0500000000000000'};
            case 'selectedWalletSummary':
              return {'version': 2, 'number': 1, 'count': 1};
            default:
              throw MissingPluginException(call.method);
          }
        });
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          signer.dispose();
          await eventSubscription.cancel();
          messenger.setMockMethodCallHandler(channel, null);
        });
        recovery.onLaunch = () async {
          final result = await completion.future;
          restored = result == RecoveryOutcome.completed;
          return result;
        };
        // Use the production VaultApp bootstrap, PlatformVaultClient decoder,
        // AppController and ProductShell. Only native boundaries use public
        // fixture replies; no route/private-field/entry-event injection occurs.
        await tester.pumpWidget(
          VaultApp(
            controller: signer,
            vaultService: PlatformVaultClient(),
            recoveryService: recovery,
            passphraseService: PassphraseFake(),
            accountDisplayNameStore: EditorStore(),
            connectionStateService: ConnectionFake(),
          ),
        );
        await tester.pumpAndSettle();
        final app = tester
            .widget<ProductShell>(find.byType(ProductShell))
            .controller;
        expect(app.stage, AppStage.welcome);
        expect(app.initialPresentationReady, isTrue);
        expect(tester.binding.sendFramesToEngine, isTrue);
        expect(inventoryStates, contains('empty'));
        await tester.tap(vaultControl(VaultSemanticIds.setupRestore));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
        await checkPhoneThroughPreparation(tester);
        expect(app.stage, AppStage.protection);
        await tester.tap(vaultControl(VaultSemanticIds.setupRestore));
        await tester.pumpAndSettle();
        expect(app.setupFlow.method, SetupCredentialMethod.pin);
        expect(app.setupFlow.useBiometrics, isFalse);
        await tester.tap(vaultControl(VaultSemanticIds.setupLockContinue));
        await _paint(tester);
        expect(recovery.calls, [
          (RecoveryMode.restore, RecoveryProfile.androidStrongBox),
        ]);
        expect(app.recoveryBusy, isTrue);
        expect(app.recoveryPresentationCovered, isTrue);
        expect(find.byType(HomeScreen), findsNothing);
        if (inactiveReturn) app.onLifecycle(AppLifecycleState.inactive);
        completion.complete(RecoveryOutcome.completed);
        await _paint(tester);
        if (inactiveReturn) {
          expect(app.setupFlow.active, isFalse);
          expect(inspections, 0);
          expect(find.byType(HomeScreen), findsNothing);
          app.onLifecycle(AppLifecycleState.resumed);
          await _paint(tester);
        }
        expect(app.setupFlow.active, isFalse);
        expect(app.recoveryBusy, isFalse);
        expect(app.inventoryBusy, isTrue);
        expect(inspections, 1);
        expect(app.pendingWalletEntryPresentation, isNull);
        expect(entryEvents, isEmpty);
        expect(find.byType(HomeScreen), findsNothing);
        // The launch surface was already released for Welcome. This later
        // inventory wait must not rearm the first-frame bootstrap gate.
        expect(tester.binding.sendFramesToEngine, isTrue);
        Object? acknowledged;
        var acknowledgedCount = 0;
        var plateLifted = false;
        final allowPlateLift = Completer<void>();
        Future<void>? nativePlate;
        if (config.event) {
          // Native presentation-only model: the wire reply can arrive before
          // the native plate is physically removed. This adds NO Dart gate or
          // simulated overlay and proves nothing about Android composition.
          nativePlate = _entryEvent(11).then((reply) async {
            acknowledged = reply;
            acknowledgedCount++;
            await allowPlateLift.future;
            plateLifted = true;
          });
          await _paint(tester);
          expect(entryEvents.single.epoch, 11);
          expect(app.pendingWalletEntryPresentation, same(entryEvents.single));
          expect(acknowledgedCount, 0);
          expect(app.walletEntryPresentationSurface, isNull);
          if (!config.interruptReveal) {
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            await tester.pump();
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
            await _paint(tester);
            expect(
              app.pendingWalletEntryPresentation,
              same(entryEvents.single),
            );
          }
        }
        openedReply.complete({
          'version': 2,
          'status': 'opened',
          'inventory': inventory(),
        });
        await _paint(tester);
        if (config.event) {
          final transition = find.byType(VaultEntryTransition);
          expect(transition, findsOneWidget);
          expect(
            tester.widget<VaultEntryTransition>(transition).completionSerial,
            1,
          );
          final entryElement = tester.element(transition);
          expect(
            find.byKey(const ValueKey('vault-entry-reveal')),
            findsOneWidget,
          );
          // Real transition excludes public semantics while its ticker runs.
          expect(find.bySemanticsLabel('Scan request'), findsNothing);
          if (config.interruptReveal) {
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            await tester.pump();
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
          }
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pumpAndSettle();
          expect(tester.element(transition), same(entryElement));
          expect(
            find.byKey(const ValueKey('vault-entry-reveal')),
            findsNothing,
          );
          await _paint(tester);
          expect(acknowledged, {
            'version': 2,
            'epoch': 11,
            'revision': 1,
            'surface': 'home',
            'rendered': true,
          });
          expect(acknowledgedCount, 1);
          expect(plateLifted, isFalse);
        } else {
          await tester.pumpAndSettle();
        }
        expect(app.stage, AppStage.shell);
        expect(app.setupCompletionSerial, 1);
        expect(app.walletEntryState, WalletEntryState.opened);
        expect(app.hasLockedVault, isTrue);
        expect(app.hasViewingContext, isTrue);
        expect(app.inventoryBusy, isFalse);
        expect(app.recoveryPresentationCovered, isFalse);
        expect(app.initialPresentationReady, isTrue);
        expect(tester.binding.sendFramesToEngine, isTrue);
        expect(app.pendingWalletEntryPresentation, isNull);
        expect(app.walletEntryPresentationSurface, WalletEntrySurface.home);
        expect(entryEvents, hasLength(config.event ? 1 : 0));
        expect(inspections, 1);
        expect(find.byType(HomeScreen), findsOneWidget);
        final home = vaultControl(VaultSemanticIds.screenHome);
        expect(home, findsOneWidget);
        expect(
          tester.getSemantics(home).getSemanticsData().identifier,
          VaultSemanticIds.screenHome,
        );
        final scan = vaultControl(VaultSemanticIds.actionScanRequest);
        expect(scan.hitTestable(), findsOneWidget);
        expect(
          tester
              .getSemantics(scan)
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isTrue,
        );
        if (config.event) {
          allowPlateLift.complete();
          await tester.runAsync(() => nativePlate!);
          expect(plateLifted, isTrue);
          await tester.pump(const Duration(milliseconds: 100));
          expect(home, findsOneWidget);
          expect(scan.hitTestable(), findsOneWidget);
          expect(acknowledgedCount, 1);
          expect(app.setupCompletionSerial, 1);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
  for (final resultWhileInactive in [false, true]) {
    testWidgets(
      'Android-like existing PIN unlock retains Home semantics with delayed plate lift ${resultWhileInactive ? 'result while inactive' : 'result after resume'}',
      (tester) async {
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final signer = VaultController(CustodyObservationNative());
        final opened = Completer<Map<String, dynamic>>();
        const channel = MethodChannel('com.keplr.vizor.vault/native');
        final messenger = tester.binding.defaultBinaryMessenger;
        final inventory = <String, dynamic>{
          'version': 1,
          'state': 'locked',
          'profile': RecoveryProfile.androidStrongBox.wireId,
          'recoveryEligible': true,
        };
        var inspections = 0;
        var locks = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'networkState':
              return {
                'version': 1,
                'network': signerNetworkState.network,
                'epoch': signerNetworkState.epoch + 1,
              };
            case 'vaultInventory':
              return inventory;
            case 'vaultInspect':
              expect(call.arguments, {'version': 2});
              inspections++;
              if (inspections == 1) {
                return {
                  'version': 2,
                  'status': 'opened',
                  'inventory': inventory,
                };
              }
              return opened.future;
            case 'lockVaultWallet':
              expect(call.arguments, {'version': 1});
              locks++;
              return {'version': 1, 'status': 'locked'};
            case 'walletSelectionSession':
              return {'version': 1, 'session': '0500000000000000'};
            case 'selectedWalletSummary':
              return {'version': 2, 'number': 1, 'count': 1};
            default:
              throw MissingPluginException(call.method);
          }
        });
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          signer.dispose();
          messenger.setMockMethodCallHandler(channel, null);
        });
        await tester.pumpWidget(
          VaultApp(
            controller: signer,
            vaultService: PlatformVaultClient(),
            passphraseService: PassphraseFake(),
            accountDisplayNameStore: EditorStore(),
            connectionStateService: ConnectionFake(),
          ),
        );
        await _paint(tester);
        final app = tester
            .widget<ProductShell>(find.byType(ProductShell))
            .controller;
        await tester.pumpAndSettle();
        expect(inspections, 1);
        expect(app.stage, AppStage.shell);
        expect(app.setupCompletionSerial, 0);
        expect(vaultControl(VaultSemanticIds.screenHome), findsOneWidget);
        final formerTransition = tester.element(
          find.byType(VaultEntryTransition),
        );
        // Exercise the real Lock route retirement and second inspect. No setup
        // completion or animation serial is manufactured for this unlock.
        final locking = app.lockWallet();
        await _paint(tester);
        expect(locks, 1);
        expect(inspections, 2);
        expect(app.inventoryBusy, isTrue);
        expect(find.byType(HomeScreen), findsNothing);
        Object? acknowledged;
        var replies = 0;
        var plateLifted = false;
        final allowPlateLift = Completer<void>();
        // Model only delayed native consumption of the exact ACK. There is no
        // test-created Flutter cover, readiness rule or native auth bypass.
        final nativePlate = _entryEvent(23).then((reply) async {
          acknowledged = reply;
          replies++;
          await allowPlateLift.future;
          plateLifted = true;
        });
        await _paint(tester);
        final event = app.pendingWalletEntryPresentation;
        expect(event?.epoch, 23);
        expect(app.initialPresentationReady, isTrue);
        expect(app.walletEntryPresentationSurface, isNull);
        expect(replies, 0);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        if (resultWhileInactive) {
          opened.complete({
            'version': 2,
            'status': 'opened',
            'inventory': inventory,
          });
          await _paint(tester);
          expect(replies, 0);
          expect(app.walletEntryPresentationSurface, isNull);
        }
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        if (!resultWhileInactive) {
          opened.complete({
            'version': 2,
            'status': 'opened',
            'inventory': inventory,
          });
        }
        await _paint(tester);
        await tester.pumpAndSettle();
        await _paint(tester);
        expect(acknowledged, {
          'version': 2,
          'epoch': 23,
          'revision': 1,
          'surface': 'home',
          'rendered': true,
        });
        expect(replies, 1);
        expect(plateLifted, isFalse);
        expect(app.stage, AppStage.shell);
        expect(app.walletEntryState, WalletEntryState.opened);
        expect(app.hasViewingContext, isTrue);
        expect(app.inventoryBusy, isFalse);
        expect(app.setupCompletionSerial, 0);
        expect(
          tester
              .widget<VaultEntryTransition>(find.byType(VaultEntryTransition))
              .completionSerial,
          0,
        );
        expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
        final home = vaultControl(VaultSemanticIds.screenHome);
        final scan = vaultControl(VaultSemanticIds.actionScanRequest);
        expect(home, findsOneWidget);
        expect(
          tester.getSemantics(home).getSemanticsData().identifier,
          VaultSemanticIds.screenHome,
        );
        expect(scan.hitTestable(), findsOneWidget);
        expect(
          tester
              .getSemantics(scan)
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isTrue,
        );
        final homeElement = tester.element(home);
        allowPlateLift.complete();
        await tester.runAsync(() => nativePlate);
        await tester.pump(const Duration(milliseconds: 100));
        expect(plateLifted, isTrue);
        expect(tester.element(home), same(homeElement));
        expect(app.pendingWalletEntryPresentation, isNull);
        expect(replies, 1);
        expect(inspections, 2);
        expect(locks, 1);
        expect(
          tester.element(find.byType(VaultEntryTransition)),
          isNot(same(formerTransition)),
        );
        await tester.runAsync(() => locking);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
