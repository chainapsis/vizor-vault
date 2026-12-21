import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/ascii_field.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/features/connectivity/widgets/connection_signal_panel.dart';

void main() {
  testWidgets('signal wave stops while concealed inactive and reduced', (
    tester,
  ) async {
    ConnectionSignalPanel.debugDisableMotion = false;
    addTearDown(() => ConnectionSignalPanel.debugDisableMotion = true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    Widget page({
      bool visible = true,
      bool reduced = false,
      bool currentUi = false,
      ConnectionSignal signal = ConnectionSignal.active,
    }) => MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: TickerMode(
          enabled: visible,
          child: Scaffold(
            body: ConnectionSignalPanel(signal: signal, currentUi: currentUi),
          ),
        ),
      ),
    );
    dynamic ripple() {
      final paints = tester.widgetList<CustomPaint>(find.byType(CustomPaint));
      final dynamic painter = paints
          .singleWhere(
            (p) => p.painter.runtimeType.toString() == '_RipplePainter',
          )
          .painter;
      return painter;
    }

    double wave() => ripple().wave.value as double;

    await tester.pumpWidget(page());
    expect(
      tester
          .getSize(find.byKey(const ValueKey('connection-signal-panel')))
          .height,
      164,
    );
    expect(tester.widget<Icon>(find.byIcon(VaultIcons.wifiAlert)).size, 64);
    expect(
      ripple().amber,
      tester.element(find.byType(ConnectionSignalPanel)).colors.warn,
    );
    await tester.pump(const Duration(milliseconds: 100));
    final moving = wave();
    await tester.pump(const Duration(milliseconds: 100));
    expect(wave() - moving, closeTo(100 / 4800, .00001));
    final Animation<double> retainedWave = ripple().wave;
    final Animation<double> retainedPresence = ripple().presence;
    await tester.pumpWidget(page(currentUi: true));
    final currentWave = retainedWave.value;
    final currentPresence = retainedPresence.value;
    await tester.pump(const Duration(milliseconds: 500));
    expect(retainedWave.value, currentWave);
    expect(retainedPresence.value, currentPresence);
    expect(
      tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .where(
            (paint) => paint.painter.runtimeType.toString() == '_RipplePainter',
          ),
      isEmpty,
    );
    await tester.pumpWidget(page());
    await tester.pump(const Duration(milliseconds: 100));
    expect(wave(), greaterThan(currentWave));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    final inactive = wave();
    await tester.pump(const Duration(milliseconds: 500));
    expect(wave(), inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(wave(), greaterThan(inactive));
    await tester.pumpWidget(page(visible: false));
    final hidden = wave();
    await tester.pump(const Duration(milliseconds: 500));
    expect(wave(), hidden);
    await tester.pumpWidget(page(reduced: true));
    final still = wave();
    await tester.pump(const Duration(milliseconds: 500));
    expect(wave(), still);
    await tester.pumpWidget(
      page(reduced: true, signal: ConnectionSignal.manual),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(VaultIcons.info), findsOneWidget);
    expect(find.byType(AsciiField), findsNothing);
    await tester.pumpWidget(
      page(reduced: true, signal: ConnectionSignal.observedOff),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(VaultIcons.wifiOff), findsOneWidget);
    expect(find.byType(AsciiField), findsOneWidget);
    expect(
      tester.widget<AsciiField>(find.byType(AsciiField)).color,
      Colors.white.withValues(alpha: .37),
    );
    final colors = tester.element(find.byType(ConnectionSignalPanel)).colors;
    expect(
      tester
          .widgetList<ColoredBox>(
            find.descendant(
              of: find.byType(ConnectionSignalPanel),
              matching: find.byType(ColoredBox),
            ),
          )
          .map((box) => box.color),
      contains(colors.ok),
    );
    expect(tester.takeException(), isNull);
  });
}
