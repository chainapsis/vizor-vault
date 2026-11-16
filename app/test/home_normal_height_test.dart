import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/app_messages.dart';
import 'package:vault/ui/copy/shell_copy.dart';
import 'package:vault/ui/home_presentation.dart';
import 'package:vault/ui/passphrase_wallet_badge.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';

class _Names implements AccountDisplayNameStore {
  @override
  Future<AccountDisplayName?> load() async =>
      AccountDisplayName.defaultAccount0;
  @override
  Future<void> save(AccountDisplayName name) async {}
  @override
  Future<void> clear() async {}
}

void main() {
  setUpAll(loadCaptureFonts);
  // Exploratory mode forces only the compact predicate through MediaQuery;
  // physical constraints remain the requested viewport. Final captures do not
  // use this mode. It also records the unsafe normal layout below the boundary.
  const probe = bool.fromEnvironment('VAULT_NORMAL_HOME_PROBE');
  const output = String.fromEnvironment('VAULT_DECISIONS_CAPTURE_DIR');
  const minimumNormal = 747.0;
  final dialPositions = <String, Rect>{};
  for (final size in const [
    Size(360, 800),
    Size(360, 780),
    Size(360, 760),
    Size(375, 788),
    Size(360, 748),
    Size(360, 747),
    Size(360, 746),
    Size(360, 744),
    Size(360, 743),
    Size(360, 742),
  ]) {
    for (final safeTop in [24.0, 47.0]) {
      for (final brightness in Brightness.values) {
        for (final badge in [false, true]) {
          for (final withCard in [false, true]) {
            final name =
                '${size.width.toInt()}x${size.height.toInt()}-safe${safeTop.toInt()}-'
                '${brightness.name}-badge$badge-card$withCard';
            testWidgets('normal Home boundary $name', (t) async {
              t.view.physicalSize = size;
              t.view.devicePixelRatio = 1;
              addTearDown(t.view.resetPhysicalSize);
              addTearDown(t.view.resetDevicePixelRatio);
              final signer = VaultController(CustodyObservationNative());
              final passphrase = PassphraseFake()
                ..selected = badge
                    ? WalletContextKind.passphrase
                    : WalletContextKind.base;
              final app = AppController(
                signer,
                vaultService: MemoryVaultService(
                  state: VaultState.locked,
                  profile: 'android-strongbox',
                ),
                passphraseService: passphrase,
                networkService: RemovalNetworkService(),
                accountDisplayNameStore: _Names(),
                accountAvatarStore: MemoryAvatarStore(),
              );
              addTearDown(() {
                app.dispose();
                signer.dispose();
              });
              await app.refreshInventory();
              app.recoveryMessage = AppMessage.phraseScreenshotExposure;
              final boundary = GlobalKey();
              Widget wrap(Widget child) => RepaintBoundary(
                key: boundary,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: buildAppTheme(brightness),
                  home: MediaQuery(
                    data: MediaQueryData(
                      size: probe ? Size(size.width, 844) : size,
                      padding: EdgeInsets.only(top: safeTop, bottom: 34),
                      textScaler: TextScaler.noScaling,
                    ),
                    child: Scaffold(body: child),
                  ),
                ),
              );
              await t.pumpWidget(wrap(ProductShell(controller: app)));
              await t.pumpAndSettle();
              final production = t.widget<HomePresentation>(
                find.byType(HomePresentation),
              );
              final sourceCard = production.guidance!;
              // Two approved sentences, each short enough for one line here,
              // plus the production action row. No new product copy or widget.
              final card = HomeGuidanceCard(
                kind: 'height-fixture',
                icon: sourceCard.icon,
                message:
                    '${ShellCopy.checkThisWallet}\n${ShellCopy.checkThisWalletBeforeContinuing}',
                actions: sourceCard.actions,
              );
              await t.pumpWidget(
                wrap(
                  HomePresentation(
                    header: production.header,
                    network: production.network,
                    connect: production.connect,
                    receive: production.receive,
                    scan: production.scan,
                    guidance: withCard ? card : null,
                  ),
                ),
              );
              await t.pumpAndSettle();
              expect(t.takeException(), isNull);
              expect(app.homeShowsPassphraseBadge, badge);
              expect(
                find.byType(PassphraseWalletBadge),
                badge ? findsOneWidget : findsNothing,
              );
              final home = t.widget<HomePresentation>(
                find.byType(HomePresentation),
              );
              final homeRect = t.getRect(find.byType(HomePresentation));
              expect(
                homeRect.size,
                size,
                reason: 'Probe keeps real physical constraints.',
              );
              final compact = withCard || size.height < minimumNormal;
              final header = t.getRect(find.byWidget(home.header));
              final dial = t.getRect(find.byType(HomeDialButton));
              final network = t.getRect(find.byWidget(home.network));
              final darkCard = t.getRect(
                find.byKey(const ValueKey('home-vault-card')),
              );
              expect(
                dial.width,
                closeTo(compact ? 190 : 254 * (size.width - 33) / 360, .01),
              );
              final cardRect = withCard
                  ? t.getRect(find.byType(HomeGuidanceCard))
                  : null;
              final clearance = dial.top - header.bottom;
              final record = <String, Object?>{
                'probeForcedNormal': probe,
                'viewport': [size.width, size.height],
                'safeTop': safeTop,
                'brightness': brightness.name,
                'passphraseBadge': badge,
                'card': withCard,
                'compact': compact,
                'headerBottom': header.bottom,
                'dialTop': dial.top,
                'headerClearance': clearance,
                'dialBottom': dial.bottom,
                'networkTop': network.top,
                'panelTop': t
                    .getRect(find.byKey(const ValueKey('home-action-panel')))
                    .top,
                'cardTop': cardRect?.top,
                'cardBottom': cardRect?.bottom,
              };
              if (withCard) {
                final paragraph = t.renderObject<RenderParagraph>(
                  find.text(card.message),
                );
                final painter = TextPainter(
                  text: paragraph.text,
                  textDirection: paragraph.textDirection,
                  textScaler: paragraph.textScaler,
                )..layout(maxWidth: paragraph.size.width);
                record['messageLines'] = painter.computeLineMetrics().length;
                painter.dispose();
                expect(record['messageLines'], 2);
                final action = find.text('Recovery words may be exposed');
                expect(action.hitTestable(), findsOneWidget);
                expect(
                  t.getRect(action).bottom,
                  lessThanOrEqualTo(cardRect!.bottom),
                );
              }
              if (output.isNotEmpty) {
                await t.runAsync(() async {
                  final dir = Directory(output)..createSync(recursive: true);
                  final b =
                      boundary.currentContext!.findRenderObject()!
                          as RenderRepaintBoundary;
                  final image = await b.toImage(pixelRatio: 1);
                  File('${dir.path}/$name.png').writeAsBytesSync(
                    (await image.toByteData(format: ui.ImageByteFormat.png))!
                        .buffer
                        .asUint8List(),
                  );
                  image.dispose();
                  File('${dir.path}/$name.json').writeAsStringSync(
                    const JsonEncoder.withIndent('  ').convert(record),
                  );
                });
              }
              if (!probe) {
                if (!compact) {
                  expect(clearance, greaterThanOrEqualTo(12));
                  expect(network.top - dial.bottom, greaterThanOrEqualTo(12));
                  if (cardRect != null) {
                    expect(
                      cardRect.top,
                      greaterThanOrEqualTo(darkCard.bottom + 19),
                    );
                    expect(
                      cardRect.bottom,
                      lessThanOrEqualTo(
                        t.getRect(find.byWidget(home.connect)).top - 19,
                      ),
                    );
                  }
                  final key = '$size-$safeTop-$brightness-$withCard';
                  expect(
                    dial,
                    dialPositions.putIfAbsent(key, () => dial),
                    reason: 'Badge never moves the target within the chosen card size.',
                  );
                }
              }
              await t.pumpWidget(const SizedBox.shrink());
            });
          }
        }
      }
    }
  }
  for (final config in [
    (width: 359.0, scale: 1.0, compact: true),
    (width: 360.0, scale: 1.05, compact: false),
    (width: 360.0, scale: 1.051, compact: true),
  ]) {
    testWidgets('width and text-scale compact guards stay unchanged $config', (
      t,
    ) async {
      final size = Size(config.width, 900);
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              padding: const EdgeInsets.only(top: 47, bottom: 34),
              textScaler: TextScaler.linear(config.scale),
            ),
            child: Scaffold(
              body: HomePresentation(
                header: const SizedBox(height: 103),
                network: const HomeNetworkChip(label: 'Zcash mainnet'),
                connect: const Text('Connect a wallet app'),
                receive: const Text('Check receive address'),
                scan: HomeDialButton(
                  label: 'Scan request',
                  identifier: 'scan',
                  onTap: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(
        t.getSize(find.byType(HomeDialButton)).width,
        closeTo(config.compact ? 190 : 254 * (config.width - 33) / 360, .01),
      );
      expect(t.takeException(), isNull);
    });
  }
}
