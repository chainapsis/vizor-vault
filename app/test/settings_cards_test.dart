import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/app_appearance.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/one_time_address_verification_service.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_appearance_controller.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/settings_toggle.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_components.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_icon.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';

class _Names implements AccountDisplayNameStore {
  @override
  Future<AccountDisplayName?> load() async => null;
  @override
  Future<void> save(AccountDisplayName name) async {}
  @override
  Future<void> clear() async {}
}

class _Appearance implements AppAppearanceStore {
  @override
  Future<AppAppearance> read() async => AppAppearance.system;
  @override
  Future<void> write(AppAppearance appearance) async {}
}

class _Qr implements QrAutoCloseService {
  _Qr(this.fail);
  final bool fail;
  @override
  Future<QrAutoClosePreference> read() async {
    if (fail) throw const NativeFailure('qr_preference_unavailable');
    return const QrAutoClosePreference(
      enabled: false,
      revision: 1,
      retryRequired: false,
    );
  }

  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) async => QrAutoCloseResult(
    QrAutoClosePreference(
      enabled: enabled,
      revision: expectedRevision + 1,
      retryRequired: false,
    ),
    QrAutoCloseOutcome.committed,
  );
  @override
  Future<void> cancel(String id) async {}
}

class _Verification implements OneTimeAddressVerificationService {
  _Verification(this.fail);
  final bool fail;
  @override
  Future<OneTimeAddressVerificationPreference> read() async {
    if (fail) {
      throw const NativeFailure(
        'one_time_address_verification_setting_unavailable',
      );
    }
    return const OneTimeAddressVerificationPreference(enabled: false);
  }

  @override
  Future<OneTimeAddressVerificationPreference> set({
    required bool enabled,
  }) async => OneTimeAddressVerificationPreference(enabled: enabled);
}

const _groups = <String, List<(String, VaultGlyph)>>{
  'Account': [
    ('Name', VaultGlyph.settingsScroll),
    ('Profile image', VaultGlyph.settingsUser),
    ('Network', VaultGlyph.settingsGlobe),
  ],
  'Appearance': [('Theme', VaultGlyph.settingsTheme)],
  'Protection': [
    ('Protection details', VaultGlyph.settingsShieldKeyhole),
    ('Change passcode', VaultGlyph.settingsLock),
    ('Lock wallet', VaultGlyph.settingsLogOut),
    ('Close QR screens automatically', VaultGlyph.settingsTime),
  ],
  'Wallets': [
    ('View recovery words', VaultGlyph.settingsKey),
    ('Open a passphrase wallet', VaultGlyph.settingsIncognito),
    ('Add another wallet', VaultGlyph.settingsAddNew),
  ],
  'Experimental': [
    ('One-time address verification', VaultGlyph.settingsEyeClosed),
  ],
  'About': [
    ('Version', VaultGlyph.settingsVizor),
    ('Supported network upgrade', VaultGlyph.settingsSync),
  ],
};

Future<GlobalKey> _mount(
  WidgetTester tester,
  CaptureViewport viewport, {
  bool fail = false,
  bool hidden = false,
}) async {
  configureCaptureViewport(tester, viewport, safeArea: true);
  final signer = VaultController(CustodyObservationNative());
  final app = AppController(
    signer,
    vaultService: MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    ),
    accountDisplayNameStore: _Names(),
    accountAvatarStore: MemoryAvatarStore(),
    passphraseService: PassphraseFake()
      ..selected = hidden
          ? WalletContextKind.passphrase
          : WalletContextKind.base,
    qrAutoCloseService: _Qr(fail),
    oneTimeAddressVerificationService: _Verification(fail),
  );
  final appearance = AppAppearanceController(_Appearance());
  addTearDown(() {
    app.dispose();
    signer.dispose();
    appearance.dispose();
  });
  await app.refreshInventory();
  app.selectSection(AppSection.settings);
  final boundary = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: AppAppearanceScope(
        controller: appearance,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(viewport.brightness),
          home: ProductShell(controller: app),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return boundary;
}

Future<void> _show(WidgetTester tester, String label) async {
  await tester.scrollUntilVisible(
    find.text(label),
    180,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(find.text(label));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  const channel = MethodChannel('com.chainapsis.seal/native');
  setUp(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'appVersion') {
            return {
              'version': 1,
              'name': '0.1.0',
              'build': '2026102109',
              'supportedNetworkUpgrade': 'NU6.3, NU7',
            };
          }
          throw MissingPluginException();
        }),
  );
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );

  test(
    'Settings value, description and destructive role pairs meet 4.5 to 1',
    () {
      double ratio(Color ink, Color ground) {
        final a = ink.computeLuminance(), b = ground.computeLuminance();
        return ((a > b ? a : b) + .05) / ((a < b ? a : b) + .05);
      }

      for (final brightness in Brightness.values) {
        final theme = buildAppTheme(brightness);
        final dark = brightness == Brightness.dark;
        for (final ink in [
          theme.colorScheme.onSurface,
          dark ? AppColors.darkSecondary : AppColors.lightSecondary,
          dark ? AppColors.darkPlumForeground : AppColors.lightPlumForeground,
        ]) {
          expect(
            ratio(ink, theme.colorScheme.surface),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
    },
  );

  testWidgets(
    'Settings preserves every group, ordered row and exact decorative glyph',
    (tester) async {
      await _mount(tester, captureViewports[1]);
      for (final entry in _groups.entries) {
        await _show(tester, entry.key);
        final card = find
            .ancestor(
              of: find.text(entry.key),
              matching: find.byType(VaultSurface),
            )
            .first;
        final surface = tester.widget<VaultSurface>(card);
        expect(surface.radius, 24);
        expect(surface.padding, const EdgeInsets.fromLTRB(20, 18, 20, 8));
        final labels = <String>[];
        for (final element
            in find
                .descendant(
                  of: card,
                  matching: find.byWidgetPredicate(
                    (widget) =>
                        widget is VaultListRow || widget is VaultToggleTile,
                  ),
                )
                .evaluate()) {
          final widget = element.widget;
          final String label;
          final Widget? leading;
          if (widget is VaultListRow) {
            label = widget.label;
            leading = widget.leading;
          } else {
            final tile = widget as VaultToggleTile;
            label = (tile.title as Text).data!;
            leading = tile.leading;
          }
          labels.add(label);
          expect(leading, isA<VaultIcon>());
          expect(
            (leading! as VaultIcon).glyph,
            entry.value.firstWhere((row) => row.$1 == label).$2,
          );
        }
        expect(labels, entry.value.map((row) => row.$1).toList());
        final title = tester.widget<Text>(find.text(entry.key));
        expect(title.style!.fontSize, 15);
        expect(title.style!.height, 20 / 15);
        expect(title.style!.fontWeight, FontWeight.w500);
        expect(
          find.ancestor(
            of: find.text(entry.key),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Semantics && widget.properties.header == true,
            ),
          ),
          findsOneWidget,
        );
      }
      await _show(tester, 'Remove this wallet');
      final removal = tester.widget<VaultListRow>(
        find.widgetWithText(VaultListRow, 'Remove this wallet'),
      );
      expect(removal.destructive, isTrue);
      expect((removal.leading! as VaultIcon).glyph, VaultGlyph.settingsTrash);
      expect(removal.semanticsIdentifier, VaultSemanticIds.retirementEntry);
      expect(tester.takeException(), isNull);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'Settings value wraps below its label in primary ink $brightness',
      (tester) async {
        configureCaptureViewport(tester, (
          name: 'row',
          size: const Size(320, 740),
          textScale: 2,
          brightness: brightness,
        ));
        final theme = buildAppTheme(brightness);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(36),
                child: VaultListRow(
                  settingsStyle: true,
                  label: 'Supported network upgrade',
                  value: 'NU6.3, NU7',
                  leading: const VaultIcon(VaultGlyph.settingsSync),
                  showChevron: true,
                ),
              ),
            ),
          ),
        );
        final label = tester.getRect(find.text('Supported network upgrade'));
        final value = tester.getRect(find.text('NU6.3, NU7'));
        expect(value.top, greaterThanOrEqualTo(label.bottom));
        expect(value.left, closeTo(label.left, .01));
        for (final text in ['Supported network upgrade', 'NU6.3, NU7']) {
          final widget = tester.widget<Text>(find.text(text));
          expect(widget.style!.color, theme.colorScheme.onSurface);
          expect(widget.style!.fontSize, 16);
          expect(widget.style!.fontWeight, FontWeight.w500);
          expect(widget.maxLines, isNull);
          expect(widget.overflow, isNull);
        }
        expect(
          tester.getSize(find.byType(VaultIcon).first),
          const Size.square(20),
        );
        final chevron = tester.widget<VaultIcon>(find.byType(VaultIcon).last);
        expect(chevron.glyph, VaultGlyph.settingsChevronForward);
        expect(chevron.size, 20);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final (size, scale, name) in [
    (const Size(393, 852), 1.0, '393'),
    (const Size(375, 812), 1.05, '375-105'),
    (const Size(320, 740), 2.0, '320-200'),
  ]) {
    for (final brightness in Brightness.values) {
      final viewport = (
        name: '$name-${brightness.name}',
        size: size,
        textScale: scale,
        brightness: brightness,
      );
      for (final state in ['normal', 'unchecked', 'passphrase']) {
        testWidgets('Settings cards $state ${viewport.name}', (tester) async {
          final boundary = await _mount(
            tester,
            viewport,
            fail: state == 'unchecked',
            hidden: state == 'passphrase',
          );
          Future<void> capture(String position) => captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'settings-$state-$position',
            viewport: viewport,
            primaryControls: const ['Settings'],
            evidence: {'fixture': 'public synthetic presentation'},
          );
          await capture('top');
          for (final title
              in state == 'passphrase'
                  ? ['Wallets']
                  : ['Protection', 'Experimental']) {
            await _show(tester, title);
            await capture(title.toLowerCase());
            if (state == 'unchecked') {
              final card = find
                  .ancestor(
                    of: find.text(title),
                    matching: find.byType(VaultSurface),
                  )
                  .first;
              expect(
                find.descendant(
                  of: card,
                  matching: find.text('Check setting again'),
                ),
                findsOneWidget,
              );
              final retry = tester.widget<VaultListRow>(
                find.descendant(
                  of: card,
                  matching: find.widgetWithText(
                    VaultListRow,
                    'Check setting again',
                  ),
                ),
              );
              expect(
                (retry.leading! as VaultIcon).glyph,
                VaultGlyph.settingsRenew,
              );
              expect(retry.onTap, isNotNull);
              final message = find.descendant(
                of: card,
                matching: find.text(
                  title == 'Protection'
                      ? 'The setting could not be checked. Try again.'
                      : 'This setting could not be checked. Try again.',
                ),
              );
              expect(message, findsOneWidget);
              expect(
                DefaultTextStyle.of(tester.element(message)).style.fontSize,
                16,
              );
              await Scrollable.ensureVisible(
                tester.element(message),
                alignment: .12,
              );
              await tester.pumpAndSettle();
              await capture('${title.toLowerCase()}-retry');
            }
            if (state == 'passphrase') {
              expect(find.text('Close passphrase wallet'), findsOneWidget);
            }
          }
          await _show(
            tester,
            state == 'passphrase' ? 'About' : 'Remove this wallet',
          );
          final position = tester
              .state<ScrollableState>(find.byType(Scrollable).first)
              .position;
          position.jumpTo(position.maxScrollExtent);
          await tester.pumpAndSettle();
          await capture('bottom');
        });
      }
    }
  }
}
