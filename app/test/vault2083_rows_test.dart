import 'package:vault/data/wallet_selection_session.dart';

import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/app_appearance.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/main.dart';
import 'package:vault/ui/app_appearance_controller.dart';
import 'package:vault/ui/app_appearance_sheet.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/disclosure_row.dart';
import 'package:vault/ui/vault_components.dart';
import 'package:vault/ui/vault_sheet.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/passphrase_fakes.dart';
import 'support/uiux_round1_capture.dart' show precacheVisibleImages;
import 'support/vault_semantic_finders.dart';

Widget rowsHost(
  Widget child, {
  double width = 375,
  double scale = 1,
  Brightness brightness = Brightness.light,
  bool reduced = false,
}) => MaterialApp(
  theme: buildAppTheme(brightness),
  home: MediaQuery(
    data: MediaQueryData(
      textScaler: TextScaler.linear(scale),
      disableAnimations: reduced,
    ),
    child: Scaffold(
      body: Center(
        child: SizedBox(
          width: width,
          child: VaultSurface(padding: const EdgeInsets.all(16), child: child),
        ),
      ),
    ),
  ),
);

Finder rowPressFor(Finder content) =>
    find.ancestor(of: content, matching: find.byType(VaultRowPress)).first;

void expectCardPress(WidgetTester tester, Finder press) {
  final ink = find.descendant(of: press, matching: find.byType(InkWell)).first;
  final widget = tester.widget<InkWell>(ink);
  expect(widget.borderRadius, BorderRadius.circular(12));
  expect(widget.splashFactory, NoSplash.splashFactory);
  expect(VaultCardPressScope.maybeOf(tester.element(ink)), isNotNull);
}

class RowsAppearanceStore implements AppAppearanceStore {
  Completer<void>? pending;
  int writes = 0;
  AppAppearance value = AppAppearance.system;
  @override
  Future<AppAppearance> read() async => value;
  @override
  Future<void> write(AppAppearance next) async {
    writes++;
    await pending?.future;
    value = next;
  }
}

void main() {
  WalletSelectionSession.observe('0100000000000000');
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  testWidgets('short metadata values leave remaining width to the label', (
    tester,
  ) async {
    await tester.pumpWidget(
      rowsHost(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: const [
            VaultListRow(label: 'Supported network upgrade', value: 'NU7'),
            VaultListRow(label: 'Version', value: '0.1.0 (2026102082)'),
          ],
        ),
      ),
    );
    final label = tester.getRect(find.text('Supported network upgrade'));
    final value = tester.getRect(find.text('NU7'));
    final row = tester.getRect(find.widgetWithText(VaultListRow, 'NU7'));
    expect(label.width, greaterThan(row.width / 2));
    expect(label.height, closeTo(22, 1));
    expect(value.width, lessThan(row.width / 4));
    expect(value.left, greaterThanOrEqualTo(label.right + 12));
    expect(
      value.right,
      closeTo(tester.getRect(find.text('0.1.0 (2026102082)')).right, .01),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('long settings values wrap within half the content width', (
    tester,
  ) async {
    await tester.pumpWidget(
      rowsHost(
        const VaultListRow(
          label: 'Version',
          value: '0.1.0 (2026102082) extended public version metadata',
        ),
      ),
    );
    final value = tester.getRect(
      find.text('0.1.0 (2026102082) extended public version metadata'),
    );
    final row = tester.getRect(find.byType(VaultListRow));
    expect(value.width, lessThanOrEqualTo(row.width / 2));
    expect(value.height, greaterThan(22));
    expect(
      tester
          .widget<Text>(
            find.text('0.1.0 (2026102082) extended public version metadata'),
          )
          .textAlign,
      TextAlign.end,
    );
    expect(tester.takeException(), isNull);
  });

  for (final (width, scale) in [(375.0, 1.0), (320.0, 2.0)]) {
    testWidgets('settings labels and values retain alignment $width/$scale', (
      tester,
    ) async {
      const values = {
        'Network': 'Testnet',
        'Theme': 'Use device settings',
        'Home image': 'Letter',
      };
      await tester.pumpWidget(
        rowsHost(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final entry in values.entries)
                VaultListRow(
                  label: entry.key,
                  value: entry.value,
                  onTap: () {},
                ),
            ],
          ),
          width: width,
          scale: scale,
        ),
      );
      double? right;
      for (final entry in values.entries) {
        final label = tester.getRect(find.text(entry.key));
        final value = tester.getRect(find.text(entry.value));
        if (scale == 1) {
          expect(value.left, greaterThanOrEqualTo(label.right + 12));
          if (right != null) expect(value.right, closeTo(right, .01));
          right = value.right;
        } else {
          expect(value.left, closeTo(label.left, .01));
          expect(value.top, closeTo(label.bottom + 4, .01));
          expect(
            tester.widget<Text>(find.text(entry.value)).textAlign,
            TextAlign.start,
          );
        }
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a disabled row retains its chevron reservation and identifier', (
    tester,
  ) async {
    await tester.pumpWidget(
      rowsHost(
        const VaultListRow(
          label: 'Network',
          value: 'Mainnet',
          showChevron: true,
          semanticsIdentifier: VaultSemanticIds.settingsNetwork,
        ),
      ),
    );
    final node = tester.getSemantics(
      vaultControl(VaultSemanticIds.settingsNetwork),
    );
    expect(
      node,
      isSemantics(isButton: true, hasEnabledState: true, isEnabled: false),
    );
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isFalse);
    expect(
      tester.widget<VaultRowPress>(find.byType(VaultRowPress)).onTap,
      isNull,
    );
  });

  for (final brightness in Brightness.values) {
    testWidgets('disclosure header alone owns shared press paint $brightness', (
      tester,
    ) async {
      var bodyTaps = 0;
      await tester.pumpWidget(
        rowsHost(
          VaultDisclosureRow(
            label: 'Details',
            children: [
              TextButton(
                onPressed: () => bodyTaps++,
                child: const Text('Body action'),
              ),
            ],
          ),
          brightness: brightness,
        ),
      );
      final press = rowPressFor(find.text('Details'));
      expectCardPress(tester, press);
      expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNull);
      await tester.tap(find.text('Details'));
      await tester.pumpAndSettle();
      final header = tester.getRect(press);
      final body = tester.getRect(find.text('Body action'));
      expect(body.top, greaterThanOrEqualTo(header.bottom));
      expect(
        find.ancestor(
          of: find.text('Body action'),
          matching: find.byType(VaultRowPress),
        ),
        findsNothing,
      );
      await tester.tap(find.text('Body action'));
      await tester.pumpAndSettle();
      expect(bodyTaps, 1);
      expect(find.text('Body action'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('disclosure preserves semantic activation and rebuild state', (
    tester,
  ) async {
    Widget view(bool reduced) => rowsHost(
      const VaultDisclosureRow(
        key: ValueKey('stateful-disclosure'),
        label: 'Details',
        children: [Text('Exact body')],
      ),
      reduced: reduced,
    );
    await tester.pumpWidget(view(false));
    final node = tester.getSemantics(find.bySemanticsLabel('Details'));
    expect(
      node,
      isSemantics(
        hasExpandedState: true,
        isExpanded: false,
        hasTapAction: true,
      ),
    );
    tester.binding.renderViews.single.owner!.semanticsOwner!.performAction(
      node.id,
      SemanticsAction.tap,
    );
    await tester.pumpAndSettle();
    expect(find.text('Exact body'), findsOneWidget);
    await tester.pumpWidget(view(true));
    await tester.pump();
    expect(find.text('Exact body'), findsOneWidget);
    expect(
      tester.widget<Expansible>(find.byType(Expansible)).controller.isExpanded,
      isTrue,
    );
    final expanded = tester.getSemantics(find.bySemanticsLabel('Details'));
    expect(expanded, isSemantics(isExpanded: true));
    tester.binding.renderViews.single.owner!.semanticsOwner!.performAction(
      expanded.id,
      SemanticsAction.tap,
    );
    await tester.pumpAndSettle();
    expect(find.text('Exact body'), findsNothing);
  });

  testWidgets('theme rows share card press and become inert during save', (
    tester,
  ) async {
    final store = RowsAppearanceStore()..pending = Completer<void>();
    final controller = AppAppearanceController(store);
    addTearDown(controller.dispose);
    await controller.load();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showAppAppearanceSheet(context, controller),
              child: const Text('Choose theme'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Choose theme'));
    await tester.pumpAndSettle();
    final dark = vaultControl(VaultSemanticIds.settingsThemeDark);
    final tile = find.descendant(of: dark, matching: find.byType(ListTile));
    expectCardPress(tester, rowPressFor(tile));
    expect(tester.widget<ListTile>(tile).onTap, isNull);
    expect(tester.getSize(tile).height, 52);
    await tester.tap(dark);
    await tester.pump();
    expect(store.writes, 1);
    final light = vaultControl(VaultSemanticIds.settingsThemeLight);
    final lightTile = find.descendant(
      of: light,
      matching: find.byType(ListTile),
    );
    expect(tester.widget<VaultRowPress>(rowPressFor(lightTile)).onTap, isNull);
    expect(tester.widget<ListTile>(lightTile).enabled, isFalse);
    await tester.tap(light, warnIfMissed: false);
    await tester.pump();
    expect(store.writes, 1);
    store.pending!.complete();
    await tester.pumpAndSettle();
    expect(controller.value, AppAppearance.dark);
    expect(find.text('Choose theme'), findsOneWidget);
    expect(find.text('Dark'), findsNothing);
  });

  testWidgets('network choices keep keys, selection and shared press', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    const channel = MethodChannel('com.chainapsis.seal/native');
    var network = 1;
    var epoch = signerNetworkState.epoch + 1;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'networkState') {
        return {'version': 1, 'network': network, 'epoch': epoch};
      }
      if (call.method == 'walletSelectionSession') {
        return {'version': 1, 'session': '0100000000000000'};
      }
      if (call.method == 'networkSwitch') {
        network = (call.arguments as Map)['target'] as int;
        return {'version': 1, 'network': network, 'epoch': ++epoch};
      }
      throw MissingPluginException();
    });
    addTearDown(
      () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await verifyNativeSignerNetwork();
    final signer = VaultController(CustodyObservationNative());
    addTearDown(signer.dispose);
    await tester.pumpWidget(
      VaultApp(
        controller: signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
        passphraseService: PassphraseFake(),
      ),
    );
    await tester.pumpAndSettle();
    await precacheVisibleImages(tester);
    await tester.pumpAndSettle();
    expect(
      vaultControl(VaultSemanticIds.settingsEntry).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(
      vaultControl(VaultSemanticIds.settingsEntry).hitTestable(),
    );
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('network-row'));
    await tester.scrollUntilVisible(row, 200);
    expect(tester.widget<VaultListRow>(row).value, 'Mainnet');
    await tester.tap(row);
    await tester.pumpAndSettle();
    final mainnet = find.byKey(const ValueKey('network-mainnet-option'));
    final testnet = find.byKey(const ValueKey('network-testnet-option'));
    expectCardPress(tester, rowPressFor(mainnet));
    expectCardPress(tester, rowPressFor(testnet));
    expect(tester.widget<ListTile>(testnet).onTap, isNull);
    expect(tester.getSize(testnet).height, 52);
    expect(
      tester.getSemantics(
        vaultControl(VaultSemanticIds.settingsNetworkMainnet),
      ),
      isSemantics(
        label: 'Mainnet',
        isSelected: true,
        isButton: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
    final testnetAction = tester.getSemantics(
      vaultControl(VaultSemanticIds.settingsNetworkTestnetOption),
    );
    expect(
      testnetAction,
      isSemantics(
        label: 'Testnet',
        isSelected: false,
        isButton: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
    tester.binding.renderViews.single.owner!.semanticsOwner!.performAction(
      testnetAction.id,
      SemanticsAction.tap,
    );
    await tester.pumpAndSettle();
    await precacheVisibleImages(tester);
    await tester.pumpAndSettle();
    expect(kSignerNetwork, 'testnet');
    expect(tester.widget<VaultListRow>(row).value, 'Testnet');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
