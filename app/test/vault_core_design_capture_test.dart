import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/home_art.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/app_appearance.dart';
import 'package:vault/data/app_version_service.dart';
import 'package:vault/data/setup_metadata_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/data/retirement_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_appearance_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/vault_components.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/slide_to_approve.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_problem.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/address_fakes.dart';
import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';
import 'support/request_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/vault_icon_finders.dart';

class _Names implements AccountDisplayNameStore {
  AccountDisplayName? value;
  @override
  Future<AccountDisplayName?> load() async => value;
  @override
  Future<void> save(AccountDisplayName name) async {
    value = name;
  }

  @override
  Future<void> clear() async {
    value = null;
  }
}

class _Appearance implements AppAppearanceStore {
  @override
  Future<AppAppearance> read() async => AppAppearance.system;

  @override
  Future<void> write(AppAppearance value) async {}
}

void main() {
  setUpAll(loadCaptureFonts);
  setUp(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AppVersionService.channel, (call) async {
          if (call.method == 'appVersion') {
            return {
              'version': 1,
              'name': '0.1.0',
              'build': '2026101909',
              'supportedNetworkUpgrade': 'public upgrade',
            };
          }
          if (call.method == 'qrAutoCloseRead') {
            return {
              'version': 1,
              'enabled': false,
              'revision': 1,
              'retryRequired': false,
            };
          }
          if (call.method == 'oneTimeAddressVerificationRead') {
            return {'version': 1, 'enabled': false};
          }
          throw MissingPluginException();
        }),
  );
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AppVersionService.channel, null),
  );
  for (final viewport in captureViewports) {
    for (final scene in [
      'home',
      'restored-home',
      'settings',
      'name',
      'removal',
      'address-result',
    ]) {
      testWidgets('core $scene ${viewport.name}', (tester) async {
        final normalBoardState = scene == 'home' || scene == 'settings';
        configureCaptureViewport(tester, viewport, safeArea: true);
        tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
        addTearDown(tester.view.resetPadding);
        final signer = VaultController(CustodyObservationNative());
        final addresses = RecordingAddressService();
        final avatars = MemoryAvatarStore()..stored = AccountAvatar.profile03;
        final appearance = normalBoardState
            ? AppAppearanceController(_Appearance())
            : null;
        if (appearance != null) await appearance.load();
        final app = AppController(
          signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
          passphraseService: PassphraseFake(),
          addressService: addresses,
          addressCameraService: RequestCamera(),
          accountDisplayNameStore: _Names(),
          accountAvatarStore: normalBoardState ? avatars : null,
          retirementService: RecordingRetirementService(),
          networkService: RemovalNetworkService(),
        );
        addTearDown(() async {
          app.dispose();
          signer.dispose();
          appearance?.dispose();
          await addresses.privacy.close();
        });
        await app.refreshInventory();
        if (normalBoardState) await app.refreshAccountAvatar();
        if (scene == 'restored-home') {
          app.setupMetadata = const VaultSetupMetadata(
            origin: VaultSetupOrigin.restored,
            month: '2026-10',
          );
          app.connectionIntroductionPending = true;
        } else if (scene == 'settings' || scene == 'name') {
          app.selectSection(AppSection.settings);
        } else if (scene == 'removal') {
          app.openRetirement();
        } else if (scene.startsWith('address-')) {
          app.openAddressCheck();
        }
        final boundary = GlobalKey();
        Widget captureApp = MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(viewport.brightness),
          home: ProductShell(
            controller: app,
            cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
          ),
        );
        if (appearance != null) {
          captureApp = AppAppearanceScope(
            controller: appearance,
            child: captureApp,
          );
        }
        await tester.pumpWidget(
          RepaintBoundary(key: boundary, child: captureApp),
        );
        await tester.pumpAndSettle();
        if (scene == 'home') {
          expect(find.text('Unavailable'), findsNothing);
          expect(find.text('Zcash testnet'), findsOneWidget);
        } else if (scene == 'settings') {
          expect(find.text('Theme'), findsOneWidget);
          expect(find.text('System'), findsOneWidget);
        }
        if (scene == 'name') {
          await tester.tap(vaultControl(VaultSemanticIds.settingsName));
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), 'Travel');
          await tester.pumpAndSettle();
          expect(
            tester.widget<TextField>(find.byType(TextField)).controller!.text,
            'Travel',
          );
          expect(find.text('6/48'), findsOneWidget);
        }
        if (scene == 'address-result') {
          await app.addresses.start();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
        }
        if (scene == 'address-result') {
          final handle = app.addresses.scanHandle!;
          app.addresses.acceptCameraResult(app.addresses.operationId!, handle, {
            'ok': true,
            'handle': handle,
            'status': 'addressAccepted',
          });
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pumpAndSettle();
          expect(app.addresses.verification, isNotNull);
          expect(find.text('Unified address'), findsOneWidget);
          expect(find.textContaining('Orchard'), findsNothing);
        }
        expect(tester.takeException(), isNull);
        if (scene == 'removal') {
          final dock = tester.getRect(find.byType(ReviewApprovalDock));
          if (viewport.textScale == 1) {
            expect(
              tester
                  .getRect(
                    find.byKey(const ValueKey('retirement-decision-content')),
                  )
                  .center
                  .dy,
              closeTo(
                tester.getRect(find.byType(VaultShortStatusLayout)).center.dy,
                0.1,
              ),
            );
          } else {
            final scroll = tester.state<ScrollableState>(
              find.byType(Scrollable),
            );
            expect(scroll.position.maxScrollExtent, greaterThan(0));
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'core-removal-initial',
              viewport: viewport,
              primaryControls: const ['Slide to remove'],
            );
            await tester.scrollUntilVisible(
              find.text('Words may be exposed? Move your funds first'),
              200,
            );
            await tester.pumpAndSettle();
            expect(tester.getRect(find.byType(ReviewApprovalDock)), dock);
            expect(
              find.byType(ReviewApprovalDock).hitTestable(),
              findsOneWidget,
            );
          }
        }
        if (scene == 'name') {
          expect(find.text('Save').hitTestable(), findsOneWidget);
        }
        if (viewport.textScale == 1 && scene == 'settings') {
          expect(
            vaultControl(VaultSemanticIds.settingsName).hitTestable(),
            findsOneWidget,
          );
          await tester.scrollUntilVisible(
            vaultControl(VaultSemanticIds.retirementEntry),
            160,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          expect(
            vaultControl(VaultSemanticIds.retirementEntry).hitTestable(),
            findsOneWidget,
          );
          await tester.scrollUntilVisible(
            vaultControl(VaultSemanticIds.settingsName),
            -160,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          expect(
            vaultControl(VaultSemanticIds.settingsName).hitTestable(),
            findsOneWidget,
          );
        }
        if (viewport.textScale == 1 && scene != 'name' && scene != 'settings') {
          for (final element in find.byType(Scrollable).evaluate()) {
            final state = (element as StatefulElement).state as ScrollableState;
            expect(
              state.position.maxScrollExtent,
              lessThanOrEqualTo(1),
              reason: '$scene fits without scrolling',
            );
          }
        }
        if (scene == 'home' || scene == 'restored-home') {
          expect(find.text('Viewing access'), findsNothing);
          expect(find.byType(VaultZcashSeal), findsNothing);
          expect(findVaultIcon(VaultGlyph.shield), findsOneWidget);
          expect(findVaultIcon(VaultGlyph.qrScan), findsOneWidget);
        }
        if (scene == 'home' && viewport.textScale == 1) {
          final artFinder = find.byWidgetPredicate(
            (widget) =>
                widget is Image &&
                widget.image == AssetImage(HomeArt.letter.homeAsset),
          );
          expect(artFinder, findsOneWidget);
          final art = tester.getRect(artFinder);
          final scan = tester.getRect(
            vaultControl(VaultSemanticIds.actionScanRequest),
          );
          expect(
            art,
            tester.getRect(find.byKey(const ValueKey('home-artwork'))),
          );
          expect(art.bottom, lessThanOrEqualTo(scan.top));
          expect(tester.widget<Image>(artFinder).fit, BoxFit.cover);
          final panel = tester.getRect(
            find.byKey(const ValueKey('home-action-panel')),
          );
          expect(panel.contains(scan.topLeft), isTrue);
          expect(panel.contains(scan.bottomRight), isTrue);
        }
        if (scene == 'removal') {
          expect(findVaultIcon(VaultGlyph.document), findsOneWidget);
          expect(findVaultIcon(VaultGlyph.warning), findsOneWidget);
          expect(
            tester
                .widget<Text>(
                  find.text('Words may be exposed? Move your funds first'),
                )
                .style!
                .fontWeight,
            FontWeight.w500,
          );
        }
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'core-$scene',
          viewport: viewport,
          primaryControls: [
            if (scene.endsWith('home') || scene == 'home') 'Scan request',
            if (scene == 'removal') 'Slide to remove',
          ],
          evidence: const {
            'scope':
                'production widgets; synthetic public custody and camera input',
            'safeAreaTop': 47,
            'safeAreaBottom': 34,
            'versionMetadata': 'public synthetic package fields; candidate metadata is checked separately',
          },
        );
        if (scene.startsWith('address-')) {
          await app.closeAddressCheck();
          await tester.pumpAndSettle();
          expect(app.addresses.hasOwner, isFalse);
          expect(app.stage, AppStage.shell);
        }
      });
    }
  }

  testWidgets(
    'exposure guidance returns to removal without native key access',
    (tester) async {
      final native = CustodyObservationNative();
      final signer = VaultController(native);
      final retirement = RecordingRetirementService();
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      );
      final app = AppController(
        signer,
        vaultService: vault,
        retirementService: retirement,
        networkService: RemovalNetworkService(),
        passphraseService: PassphraseFake(),
      );
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      app.openRetirement();
      final reads = vault.inspections;
      app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
      expect(app.stage, AppStage.recoveryGuide);
      await app.closeRecoveryGuide();
      expect(app.stage, AppStage.retirement);
      expect(retirement.launches, isEmpty);
      expect(vault.inspections, reads);
    },
  );

  testWidgets('pending removal cannot open public guidance', (tester) async {
    final signer = VaultController(CustodyObservationNative());
    final retirement = RecordingRetirementService();
    final pending = Completer<RetirementStatus>();
    retirement.onLaunch = (_) => pending.future;
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    );
    final app = AppController(
      signer,
      vaultService: vault,
      retirementService: retirement,
      networkService: RemovalNetworkService(),
      passphraseService: PassphraseFake(),
    );
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await app.refreshInventory();
    app.openRetirement();
    final launch = app.launchRetirement();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(app.retirementBusy, isTrue);
    app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
    expect(app.stage, AppStage.retirement);
    pending.complete(RetirementStatus.cancelled);
    await launch;
    app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
    expect(app.stage, AppStage.recoveryGuide);
    await app.closeRecoveryGuide();
    expect(app.stage, AppStage.retirement);
  });
}
