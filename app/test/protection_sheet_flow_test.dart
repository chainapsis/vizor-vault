import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/connection_state_controller.dart';
import 'package:vault/ui/design_tokens.dart';
import 'package:vault/ui/vault_sheet.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';
import 'package:vault/data/vault_service.dart';

import 'account_name_editor_test.dart' show EditorStore;
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/uiux_round1_capture.dart' show loadCaptureFonts;
import 'support/vault_semantic_finders.dart';
import 'support/vault_icon_finders.dart';

const _observed = <String, dynamic>{
  'platform': 'android',
  'status': 'available',
  'physicalValidation': false,
  'details': ['Public runtime observation.'],
  'profiles': [
    {
      'id': 'android-strongbox',
      'status': 'available',
      'securityLevel': 'strongbox',
      'hardwareAuthentication': true,
      'reason': 'Public measured StrongBox reason.',
    },
  ],
};

Finder _control(String id) => find.descendant(
  of: find.byType(VaultFloatingSheet),
  matching: vaultControl(id),
);

void _expectCheckPill(WidgetTester tester, String id) {
  final button = find.descendant(
    of: _control(id),
    matching: find.byType(FilledButton),
  );
  expect(button, findsOneWidget);
  final context = tester.element(button);
  final theme = Theme.of(context);
  final surface = tester.widget<Material>(
    find.descendant(of: button, matching: find.byType(Material)),
  );
  expect(
    surface.color,
    theme.brightness == Brightness.dark
        ? AppColors.darkRaised
        : AppColors.lightGround,
  );
  final label = find.descendant(of: button, matching: find.byType(Text));
  final style = DefaultTextStyle.of(tester.element(label)).style;
  expect(style.fontSize, 16);
  expect(style.fontWeight, FontWeight.w500);
  expect(style.color, theme.colorScheme.onSurface);
  expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  late CustodyObservationNative native;
  late VaultController signer;
  late AppController app;
  late ConnectionStateController connection;
  setUp(() async {
    native = CustodyObservationNative()..onProbe = () async => _observed;
    signer = VaultController(native);
    app = AppController(
      signer,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      networkService: RemovalNetworkService(),
      passphraseService: PassphraseFake(),
      accountDisplayNameStore: EditorStore(),
    );
    connection = ConnectionStateController(ConnectionFake())
      ..onLifecycle(AppLifecycleState.resumed);
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
  });
  tearDown(() {
    app.dispose();
    signer.dispose();
    connection.dispose();
  });

  Future<void> open(
    WidgetTester tester, {
    double scale = 1,
    Size? size,
    bool reduced = false,
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.physicalSize =
        size ?? (scale == 1 ? const Size(390, 844) : const Size(320, 568));
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: child!,
        ),
        home: ProductShell(controller: app, connectionState: connection),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      vaultControl(VaultSemanticIds.settingsProtection),
      120,
    );
    await tester.ensureVisible(
      vaultControl(VaultSemanticIds.settingsProtection),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      vaultControl(VaultSemanticIds.settingsProtection).hitTestable(),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'details preserve observed checklist below protection and disclose only existing copy',
    (tester) async {
      await open(tester);
      final sheet = find.byType(VaultFloatingSheet);
      Finder text(String value) =>
          find.descendant(of: sheet, matching: find.text(value));
      expect(text('Protection details'), findsOneWidget);
      expect(text('Protected by'), findsOneWidget);
      expect(text('Secure chip'), findsOneWidget);
      final label = tester.widget<Text>(text('Protected by')).style!;
      final value = tester.widget<Text>(text('Secure chip')).style!;
      expect(label.fontSize, 15);
      expect(label.fontWeight, FontWeight.w400);
      expect(label.color, AppColors.lightSecondary);
      expect(value.fontSize, 15);
      expect(value.fontWeight, FontWeight.w500);
      expect(value.color, AppColors.lightHeading);
      _expectCheckPill(tester, VaultSemanticIds.setupCheckProtection);
      expect(
        tester.getSize(_control(VaultSemanticIds.setupCheckProtection)).height,
        48,
      );
      expect(
        tester.getTopLeft(text('Airplane Mode')).dy,
        greaterThan(tester.getBottomLeft(text('Protected by')).dy),
      );
      expect(
        tester.getTopLeft(text('Airplane Mode')).dy,
        lessThan(
          tester
              .getTopLeft(
                text('Every protected action uses this phone’s screen lock.'),
              )
              .dy,
        ),
      );
      expect(text('Keep this phone’s OS current.'), findsOneWidget);
      expect(
        find.textContaining('A passphrase wallet is not saved.'),
        findsNothing,
      );
      expect(text('Android · Checked by the app'), findsNothing);
      expect(native.probeCalls, 0);
    },
  );

  testWidgets('one sheet, actual probe, local and system Back, then X closes', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(_control(VaultSemanticIds.setupCheckProtection));
    await tester.pumpAndSettle();
    expect(native.probeCalls, 1);
    expect(
      find.descendant(
        of: _control(VaultSemanticIds.actionBack),
        matching: findVaultIcon(VaultGlyph.back),
      ),
      findsOneWidget,
    );
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('Device protection'), findsOneWidget);
    final title = tester.getRect(find.text('Device protection'));
    final back = tester.getRect(_control(VaultSemanticIds.actionBack));
    expect(title.left, back.left + VaultSheetTokens.titleClearance);
    expect(title.center.dy, closeTo(back.center.dy, .01));
    expect(find.text('Android · Checked by the app'), findsOneWidget);
    expect(find.text('Public measured StrongBox reason.'), findsOneWidget);
    expect(find.text('Available'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('Available')).style!.color,
      tester.widget<VaultIcon>(findVaultIcon(VaultGlyph.checkCircle)).color,
    );
    _expectCheckPill(tester, VaultSemanticIds.settingsRecheck);
    expect(
      tester.getSize(_control(VaultSemanticIds.settingsRecheck)).height,
      48,
    );
    expect(findVaultIcon(VaultGlyph.checkCircle), findsOneWidget);
    expect(find.text('Physically checked'), findsNothing);
    await tester.tap(_control(VaultSemanticIds.actionBack));
    await tester.pumpAndSettle();
    expect(find.text('Protection details'), findsOneWidget);
    expect(find.byType(BottomSheet), findsOneWidget);
    await tester.tap(_control(VaultSemanticIds.setupCheckProtection));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Protection details'), findsOneWidget);
    expect(app.section, AppSection.settings);
    await tester.tap(_control(VaultSemanticIds.setupCheckProtection));
    await tester.pumpAndSettle();
    await tester.tap(_control(VaultSemanticIds.actionClose));
    await tester.pumpAndSettle();
    expect(find.byType(VaultFloatingSheet), findsNothing);
    expect(app.section, AppSection.settings);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'pending recheck preserves measured report and height and may close safely',
    (tester) async {
      await open(tester);
      await tester.tap(_control(VaultSemanticIds.setupCheckProtection));
      await tester.pumpAndSettle();
      final size = tester.getSize(
        find.byKey(const ValueKey('protection-sheet-size')),
      );
      final pending = Completer<Map<String, dynamic>>();
      native.onProbe = () => pending.future;
      await tester.tap(_control(VaultSemanticIds.settingsRecheck));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Public measured StrongBox reason.'), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const ValueKey('protection-sheet-size'))),
        size,
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        tester.getSize(find.byKey(const ValueKey('protection-sheet-size'))),
        size,
      );
      await tester.tap(_control(VaultSemanticIds.actionClose));
      await tester.pump(const Duration(milliseconds: 200));
      pending.complete(_observed);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(find.byType(VaultFloatingSheet), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  for (final reduced in [false, true]) {
    testWidgets('height shrinks within the same transition; reduced=$reduced', (
      tester,
    ) async {
      final long = Map<String, dynamic>.from(_observed)
        ..['details'] = List.filled(
          5,
          'Existing public explanation for this observed profile.',
        );
      native.onProbe = () async => long;
      await open(tester, reduced: reduced);
      final size = find.byKey(const ValueKey('protection-sheet-size'));
      final shortHeight = tester.getSize(size).height;
      await tester.tap(_control(VaultSemanticIds.setupCheckProtection));
      await tester.pumpAndSettle();
      final tallHeight = tester.getSize(size).height;
      expect(tallHeight, greaterThan(shortHeight));
      await tester.tap(_control(VaultSemanticIds.actionBack));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      final halfway = tester.getSize(size).height;
      expect(halfway, lessThan(tallHeight));
      if (!reduced) expect(halfway, greaterThan(shortHeight));
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.getSize(size).height, closeTo(shortHeight, .01));
      expect(tester.takeException(), isNull);
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets(
      'large text report and controls scroll without overflow in $brightness',
      (tester) async {
        await open(tester, scale: 2, brightness: brightness);
        await tester.ensureVisible(
          _control(VaultSemanticIds.setupCheckProtection),
        );
        await tester.pumpAndSettle();
        await tester.tap(_control(VaultSemanticIds.setupCheckProtection));
        await tester.pumpAndSettle();
        await tester.ensureVisible(_control(VaultSemanticIds.settingsRecheck));
        await tester.pumpAndSettle();
        expect(
          _control(VaultSemanticIds.settingsRecheck).hitTestable(),
          findsOneWidget,
        );
        _expectCheckPill(tester, VaultSemanticIds.settingsRecheck);
        expect(
          _control(VaultSemanticIds.actionBack).hitTestable(),
          findsOneWidget,
        );
        expect(
          _control(VaultSemanticIds.actionClose).hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('compact scaled title uses full width below reachable controls', (
    tester,
  ) async {
    await open(tester, scale: 2, size: const Size(320, 740));
    await tester.ensureVisible(_control(VaultSemanticIds.setupCheckProtection));
    await tester.pumpAndSettle();
    await tester.tap(_control(VaultSemanticIds.setupCheckProtection));
    await tester.pumpAndSettle();
    final titleFinder = find.text('Device protection');
    final title = tester.getRect(titleFinder);
    final back = tester.getRect(_control(VaultSemanticIds.actionBack));
    final close = tester.getRect(_control(VaultSemanticIds.actionClose));
    expect(title.left, back.left);
    expect(title.right, close.right);
    expect(
      title.top,
      greaterThanOrEqualTo(back.bottom + VaultSheetTokens.titleGap),
    );
    expect(
      title.top,
      greaterThanOrEqualTo(close.bottom + VaultSheetTokens.titleGap),
    );
    final paragraph = tester.renderObject<RenderParagraph>(titleFinder);
    expect(
      paragraph.textScaler.scale(VaultSheetTokens.title.fontSize!),
      VaultSheetTokens.title.fontSize! * 2,
    );
    expect(
      paragraph.getBoxesForSelection(
        const TextSelection(baseOffset: 7, extentOffset: 17),
      ),
      hasLength(1),
    );
    expect(
      tester.widget<Text>(titleFinder).style!.fontSize,
      VaultSheetTokens.title.fontSize,
    );
    expect(_control(VaultSemanticIds.actionBack).hitTestable(), findsOneWidget);
    expect(
      _control(VaultSemanticIds.actionClose).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('probe failure keeps the existing unavailable guidance', (
    tester,
  ) async {
    native.onProbe = () async => throw StateError('Host probe unavailable');
    await open(tester);
    await tester.tap(_control(VaultSemanticIds.setupCheckProtection));
    await tester.pumpAndSettle();
    expect(find.text('Device protection'), findsOneWidget);
    expect(
      find.text('Native capability inspection is unavailable.'),
      findsOneWidget,
    );
    expect(findVaultIcon(VaultGlyph.checkCircle), findsNothing);
    expect(_control(VaultSemanticIds.settingsRecheck), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('invalid report never claims a physical check or availability', (
    tester,
  ) async {
    native.onProbe = () async => {
      'platform': 'android',
      'physicalValidation': true,
    };
    await open(tester);
    await tester.tap(_control(VaultSemanticIds.setupCheckProtection));
    await tester.pumpAndSettle();
    expect(signer.capability!.reportValid, isFalse);
    expect(find.textContaining('Physically checked'), findsNothing);
    expect(findVaultIcon(VaultGlyph.checkCircle), findsNothing);
    expect(find.text('Available'), findsNothing);
    expect(_control(VaultSemanticIds.settingsRecheck), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
