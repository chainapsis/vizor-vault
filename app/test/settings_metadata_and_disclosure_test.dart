import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';

import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/appearance/app_appearance_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/disclosure_row.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/passphrase_fakes.dart';
import 'support/visual_capture_helpers.dart' show precacheVisibleImages;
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

class RowsAppearanceStore implements AppAppearanceClient {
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
  WalletSelectionController.observe('0100000000000000');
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
      const values = {'Network': 'Testnet', 'Theme': 'Use device settings'};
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

  testWidgets('network choices keep keys, selection and shared press', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    const channel = MethodChannel('com.keplr.vizor.vault/native');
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
    final mainnet = vaultControl(VaultSemanticIds.settingsNetworkMainnet);
    final testnet = vaultControl(VaultSemanticIds.settingsNetworkTestnetOption);
    await tester.ensureVisible(testnet);
    await tester.pumpAndSettle();
    expect(mainnet.hitTestable(), findsOneWidget);
    expect(testnet.hitTestable(), findsOneWidget);
    final press = tester.startGesture(tester.getCenter(testnet));
    final gesture = await press;
    await tester.pump();
    final surface = find.descendant(
      of: testnet,
      matching: find.byType(AnimatedContainer),
    );
    expect(
      tester.widget<AnimatedContainer>(surface).decoration,
      isA<BoxDecoration>(),
    );
    expect(tester.getSize(testnet).height, greaterThanOrEqualTo(60));
    await gesture.cancel();
    await tester.pumpAndSettle();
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
    expect(tester.widget<Semantics>(testnet).properties.selected, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
