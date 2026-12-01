import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/core/wallet/setup_metadata_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

final class _DefaultAccountNameStore implements AccountDisplayNameClient {
  @override
  Future<AccountDisplayName?> load() async => null;

  @override
  Future<void> save(AccountDisplayName name) async {}

  @override
  Future<void> clear() async {}
}

Future<void> _capture(GlobalKey key, String name) async {
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await boundary.toImage();
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  const captureDirectory = String.fromEnvironment('VAULT_CAPTURE_DIRECTORY');
  if (captureDirectory.isEmpty) return;
  final output = File('$captureDirectory/$name.png');
  await output.parent.create(recursive: true);
  await output.writeAsBytes(bytes!.buffer.asUint8List());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    final geist = FontLoader('Geist')
      ..addFont(rootBundle.load('assets/fonts/Geist-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-Medium.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-SemiBold.ttf'));
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await Future.wait([geist.load(), icons.load()]);
  });

  const variants =
      <({String name, Size size, double scale, Brightness brightness})>[
        (
          name: 'light',
          size: Size(390, 844),
          scale: 1,
          brightness: Brightness.light,
        ),
        (
          name: 'dark',
          size: Size(390, 844),
          scale: 1,
          brightness: Brightness.dark,
        ),
        (
          name: 'large-text',
          size: Size(320, 720),
          scale: 2,
          brightness: Brightness.light,
        ),
      ];
  const homeStates =
      <
        ({
          String name,
          bool pending,
          VaultSetupMetadata? metadata,
          String heading,
        })
      >[
        (
          name: 'created',
          pending: true,
          metadata: VaultSetupMetadata(
            origin: VaultSetupOrigin.created,
            month: '2026-10',
          ),
          heading: 'Wallet',
        ),
        (
          name: 'restored',
          pending: true,
          metadata: VaultSetupMetadata(
            origin: VaultSetupOrigin.restored,
            month: '2026-10',
          ),
          heading: 'Wallet',
        ),
        (
          name: 'established',
          pending: false,
          metadata: null,
          heading: 'Wallet',
        ),
      ];

  for (final variant in variants) {
    for (final homeState in homeStates) {
      testWidgets('captures ${homeState.name} Home ${variant.name}', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = variant.size;
        tester.platformDispatcher.textScaleFactorTestValue = variant.scale;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        final signer = VaultController(CustodyObservationNative());
        final controller = AppController(
          signer,
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
          accountDisplayNameStore: _DefaultAccountNameStore(),
          accountAvatarStore: MemoryAvatarStore(),
        );
        addTearDown(() {
          controller.dispose();
          signer.dispose();
        });
        await controller.refreshInventory();
        controller
          ..connectionIntroductionPending = homeState.pending
          ..setupMetadata = homeState.metadata;
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(variant.brightness),
              home: ListenableBuilder(
                listenable: controller,
                builder: (_, _) => ProductShell(controller: controller),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(homeState.heading), findsOneWidget);
        if (homeState.pending) {
          if (variant.scale == 2) {
            await tester.scrollUntilVisible(
              find.text('Connect Vizor Wallet'),
              180,
              scrollable: find
                  .descendant(
                    of: find.byType(HomeScreen),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
          }
          expect(
            vaultControl(VaultSemanticIds.homeConnectWallet),
            findsOneWidget,
          );
          expect(find.text('Ready to sign'), findsNothing);
          expect(
            find.textContaining('scan this phone’s account QR'),
            findsNothing,
          );
          expect(
            find.textContaining('scan a request right away'),
            findsNothing,
          );
        } else {
          expect(find.text('Scan request'), findsOneWidget);
          expect(
            vaultControl(VaultSemanticIds.actionScanRequest),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('home-guidance-introduction')),
            findsNothing,
          );
        }
        expect(tester.takeException(), isNull);
        await tester.runAsync(
          () => _capture(boundary, 'home-${homeState.name}-${variant.name}'),
        );

        if (homeState.pending) {
          if (find.text('Scan request').evaluate().isEmpty) {
            final scroll = tester
                .state<ScrollableState>(
                  find.descendant(
                    of: find.byType(HomeScreen),
                    matching: find.byType(Scrollable),
                  ),
                )
                .position;
            scroll.jumpTo(scroll.maxScrollExtent);
            await tester.pumpAndSettle();
          }
          await tester.ensureVisible(find.text('Scan request'));
          await tester.pumpAndSettle();
          expect(find.text('Scan request').hitTestable(), findsOneWidget);
        }

        if (homeState.name == 'established') {
          controller.selectSection(AppSection.settings);
          await tester.pumpAndSettle();
          expect(find.text('Name and picture'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.runAsync(
            () => _capture(boundary, 'settings-${variant.name}'),
          );
        }
      });
    }
  }
}
