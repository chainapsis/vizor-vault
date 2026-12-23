import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/core/design/theme/tokens.dart';

double contrast(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  return (l1 > l2 ? l1 + .05 : l2 + .05) / (l1 > l2 ? l2 + .05 : l1 + .05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('shared serif titles and status digits use lining figures', () {
    for (final role in [
      VaultType.brand,
      VaultType.task,
      VaultType.status,
      VaultType.amount,
    ]) {
      expect(role.fontFamily, 'Young Serif');
      expect(role.fontWeight, FontWeight.w500);
      expect(role.fontFeatures, contains(const FontFeature.liningFigures()));
    }
    for (final brightness in Brightness.values) {
      final theme = buildAppTheme(brightness);
      expect(
        theme.textTheme.headlineMedium!.fontFeatures,
        contains(const FontFeature.liningFigures()),
      );
      expect(
        theme.textTheme.titleLarge!.fontFeatures,
        contains(const FontFeature.liningFigures()),
      );
    }
  });

  for (final brightness in Brightness.values) {
    test('$brightness reading and primary actions meet text contrast', () {
      final theme = buildAppTheme(brightness);
      final colors = theme.extension<VaultTheme>()!.colors;
      expect(theme.colorScheme.error, colors.danger);
      expect(theme.colorScheme.tertiary, colors.ok);
      for (final background in [
        theme.scaffoldBackgroundColor,
        theme.colorScheme.surface,
        theme.colorScheme.surfaceContainerHighest,
      ]) {
        for (final foreground in [
          theme.textTheme.bodyLarge!.color!,
          theme.textTheme.bodyMedium!.color!,
          theme.textTheme.labelMedium!.color!,
        ]) {
          expect(contrast(foreground, background), greaterThanOrEqualTo(4.5));
        }
        expect(
          contrast(theme.colorScheme.error, background),
          greaterThanOrEqualTo(3),
        );
        expect(
          contrast(theme.colorScheme.tertiary, background),
          greaterThanOrEqualTo(3),
        );
        expect(
          contrast(
            brightness == Brightness.dark
                ? VaultColors.dark.warnInk
                : VaultColors.light.warnInk,
            background,
          ),
          greaterThanOrEqualTo(3),
        );
      }
      expect(
        contrast(theme.colorScheme.onPrimary, theme.colorScheme.primary),
        greaterThanOrEqualTo(4.5),
      );
    });

    testWidgets(
      '$brightness enabled outlined controls use their outline role',
      (tester) async {
        final expected = brightness == Brightness.dark
            ? VaultColors.dark.inkTertiary
            : VaultColors.light.inkTertiary;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: Scaffold(
              body: Center(
                child: OutlinedButton(
                  key: const ValueKey('enabled-outline'),
                  onPressed: () {},
                  child: const Text('Cancel'),
                ),
              ),
            ),
          ),
        );

        final button = find.byKey(const ValueKey('enabled-outline'));
        final materials = tester.widgetList<Material>(
          find.descendant(of: button, matching: find.byType(Material)),
        );
        final shape = materials
            .map((material) => material.shape)
            .whereType<StadiumBorder>()
            .firstWhere((shape) => shape.side != BorderSide.none);
        expect(shape.side.color, expected);
        expect(shape.side.width, 1);
        expect(
          contrast(expected, buildAppTheme(brightness).scaffoldBackgroundColor),
          greaterThanOrEqualTo(3),
        );

        final style = OutlinedButtonTheme.of(tester.element(button)).style!;
        expect(style.side!.resolve({WidgetState.focused})!.color, expected);
        expect(style.side!.resolve({WidgetState.disabled}), isNull);
      },
    );

    test('$brightness switches keep distinct settled states', () {
      final theme = buildAppTheme(brightness);
      final switchTheme = theme.switchTheme;
      final offTrack = switchTheme.trackColor!.resolve({})!;
      final offThumb = switchTheme.thumbColor!.resolve({})!;
      final offOutline = switchTheme.trackOutlineColor!.resolve({})!;

      expect(offTrack, theme.colorScheme.surfaceContainerHighest);
      expect(
        offOutline,
        brightness == Brightness.dark
            ? VaultColors.dark.inkTertiary
            : VaultColors.light.inkTertiary,
      );
      expect(offThumb, offOutline);
      expect(switchTheme.trackColor!.resolve({WidgetState.selected}), isNull);
      expect(switchTheme.thumbColor!.resolve({WidgetState.selected}), isNull);
      expect(
        switchTheme.trackOutlineColor!.resolve({WidgetState.selected}),
        isNull,
      );
      expect(
        contrast(offOutline, theme.scaffoldBackgroundColor),
        greaterThanOrEqualTo(3),
      );
    });
  }

  test('the bundle contains only the active artwork', () async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final artwork = manifest.listAssets().where(
      (asset) => const [
        'assets/artwork/',
        'assets/brand/',
        'assets/marks/',
        'assets/icons/',
        'assets/illustrations/',
      ].any(asset.startsWith),
    );
    expect(
      artwork,
      unorderedEquals([
        'assets/brand/vault_mark_metal.webp',
        'assets/brand/knob_ring_metal.webp',
        'assets/brand/vizor_wallet_helmet.webp',
        'assets/brand/vizor_shield.webp',
        'assets/marks/privacy-policy.png',
        'assets/marks/vault-lock.webp',
        'assets/icons/pin-delete-ios-light.png',
        'assets/icons/pin-delete-ios-dark.png',
        for (final avatar in AccountAvatar.values) avatar.assetPath,
      ]),
    );
    expect(manifest.listAssets(), isNot(contains('assets/manifest.json')));
  });

  test('bundled type families expose their licences once', () async {
    const notices = {
      'Geist': ('Geist', 'SIL Open Font License'),
      'Geist Mono': ('Geist Mono', 'SIL Open Font License'),
      'Young Serif': ('Young Serif', 'SIL Open Font License'),
      'MaterialSymbolsRounded': ('Material Symbols Rounded', 'Apache License'),
    };
    final families =
        jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
    expect(
      families
          .where(
            (family) => (family['fonts'] as List).any(
              (font) => (font['asset'] as String).startsWith('assets/fonts/'),
            ),
          )
          .map((family) => family['family']),
      unorderedEquals(notices.keys),
    );
    for (final brightness in Brightness.values) {
      buildAppTheme(brightness);
    }
    final licences = await LicenseRegistry.licenses.toList();
    for (final (name, licenceFamily) in notices.values) {
      final matches = licences.where(
        (licence) => licence.packages.contains(name),
      );
      expect(matches, hasLength(1), reason: name);
      expect(
        matches.single.paragraphs.map((paragraph) => paragraph.text).join(' '),
        contains(licenceFamily),
        reason: name,
      );
    }
    final family = families.singleWhere((f) => f['family'] == 'Young Serif');
    expect(family['fonts'], [
      {'asset': 'assets/fonts/YoungSerif-Medium.ttf', 'weight': 500},
    ]);
    for (final descriptor in family['fonts']) {
      final font = await rootBundle.load(descriptor['asset'] as String);
      expect(font.getUint32(0), 0x00010000);
    }
  });

  testWidgets('public page keeps scaled controls reachable at narrow width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          body: SafeArea(
            child: VaultPage(
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    const VaultBrandMark(size: 40),
                    const Text('Review a request', style: VaultType.task),
                    const SizedBox(height: 360),
                    FilledButton(
                      onPressed: () {},
                      child: const Text('Restore vault'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.text('Restore vault'), 160);
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(FilledButton)).height,
      greaterThanOrEqualTo(VaultSizing.action),
    );
  });
}
