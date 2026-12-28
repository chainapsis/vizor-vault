import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_toast.dart';
import 'package:vizor_vault/core/native/toast_timing_client.dart';

const _cardKey = ValueKey('vault-toast-card');
const _headerKey = ValueKey('test-header');
const _dockKey = ValueKey('test-dock');

class _Timing implements ToastTimingClient {
  _Timing(this.duration);
  final Duration duration;
  int calls = 0;
  @override
  Future<Duration> recommendedDuration() async {
    calls++;
    return duration;
  }
}

class _Harness extends StatefulWidget {
  const _Harness({
    super.key,
    this.reduced = false,
    this.scale = 1,
    this.seconds = 4,
  });
  final bool reduced;
  final double scale;
  final int seconds;
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  final navigator = GlobalKey<NavigatorState>();
  final focus = FocusNode();
  late final timing = _Timing(Duration(seconds: widget.seconds));
  late BuildContext pageContext;
  bool enabled = true;
  bool covered = false;
  Object token = Object();

  void update({bool? enabled, bool? covered, bool newContext = false}) =>
      setState(() {
        this.enabled = enabled ?? this.enabled;
        this.covered = covered ?? this.covered;
        if (newContext) token = Object();
      });

  @override
  void dispose() {
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: buildAppTheme(Brightness.light),
    home: MediaQuery(
      data: MediaQueryData(
        size: const Size(390, 844),
        padding: const EdgeInsets.fromLTRB(0, 24, 0, 20),
        textScaler: TextScaler.linear(widget.scale),
        disableAnimations: widget.reduced,
      ),
      child: VaultToastHost(
        enabled: enabled,
        nativeCovered: covered,
        contextToken: token,
        timingClient: timing,
        child: Builder(
          builder: (context) => Navigator(
            key: navigator,
            observers: [VaultToastHost.observerOf(context)!],
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (context) {
                pageContext = context;
                return Scaffold(
                  body: Column(
                    children: [
                      const VaultToastAnchor(
                        child: SizedBox(
                          key: _headerKey,
                          height: 112,
                          width: double.infinity,
                        ),
                      ),
                      Expanded(
                        child: Center(child: TextField(focusNode: focus)),
                      ),
                      const VaultToastAnchor(
                        edge: VaultToastEdge.dock,
                        child: SizedBox(
                          key: _dockKey,
                          height: 76,
                          width: double.infinity,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ),
  );
}

Future<_HarnessState> _mount(
  WidgetTester tester, {
  bool reduced = false,
  double scale = 1,
  int seconds = 4,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final key = GlobalKey<_HarnessState>();
  await tester.pumpWidget(
    _Harness(key: key, reduced: reduced, scale: scale, seconds: seconds),
  );
  await tester.pumpAndSettle();
  return key.currentState!;
}

Future<void> _show(
  WidgetTester tester,
  BuildContext context,
  AppMessage code,
) async {
  showVaultToast(context, code);
  await tester.pump();
  await tester.pump();
}

void main() {
  testWidgets(
    'replacement has no queue and an old dismiss cannot hide its successor',
    (tester) async {
      final state = await _mount(tester);
      final dismiss = showVaultToast(
        state.pageContext,
        AppMessage.vaultCredentialChangeFailed,
      )!;
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 351));
      await _show(tester, state.pageContext, AppMessage.vaultCredentialChanged);
      dismiss();
      await tester.pump(const Duration(milliseconds: 351));
      expect(
        find.text(AppCopy.message(AppMessage.vaultCredentialChangeFailed)),
        findsNothing,
      );
      expect(
        find.text(AppCopy.message(AppMessage.vaultCredentialChanged)),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.byKey(_cardKey), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      expect(find.byKey(_cardKey), findsNothing);
    },
  );

  testWidgets(
    'full four second dwell begins after entrance and tap dismisses',
    (tester) async {
      final state = await _mount(tester);
      await _show(tester, state.pageContext, AppMessage.vaultCredentialChanged);
      await tester.pump(const Duration(milliseconds: 351));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 3999));
      expect(find.byKey(_cardKey), findsOneWidget);
      final opacity = find.ancestor(
        of: find.byKey(_cardKey),
        matching: find.byType(FadeTransition),
      );
      expect(tester.widget<FadeTransition>(opacity.first).opacity.value, 1);
      await tester.pump(const Duration(milliseconds: 2));
      await tester.pumpAndSettle();
      expect(find.byKey(_cardKey), findsNothing);
      await _show(tester, state.pageContext, AppMessage.vaultCredentialChanged);
      await tester.pump(const Duration(milliseconds: 351));
      await tester.tap(find.byKey(_cardKey));
      await tester.pumpAndSettle();
      expect(find.byKey(_cardKey), findsNothing);
    },
  );

  for (final seconds in [1, 7]) {
    testWidgets('recommended ${seconds}s respects the four second minimum', (
      tester,
    ) async {
      final state = await _mount(tester, seconds: seconds);
      await _show(tester, state.pageContext, AppMessage.vaultCredentialChanged);
      await tester.pump(const Duration(milliseconds: 351));
      await tester.pump();
      final dwell = seconds < 4 ? 4 : seconds;
      expect(state.timing.calls, 1);
      await tester.pump(Duration(milliseconds: dwell * 1000 - 1));
      expect(find.byKey(_cardKey), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 2));
      await tester.pumpAndSettle();
      expect(find.byKey(_cardKey), findsNothing);
    });
  }

  testWidgets('reduce motion fades without translation', (tester) async {
    final state = await _mount(tester, reduced: true);
    await _show(tester, state.pageContext, AppMessage.vaultCredentialChanged);
    await tester.pump(const Duration(milliseconds: 90));
    final translation = find.ancestor(
      of: find.byKey(_cardKey),
      matching: find.byType(FractionalTranslation),
    );
    expect(
      tester.widget<FractionalTranslation>(translation.first).translation,
      Offset.zero,
    );
    final opacity = find.ancestor(
      of: find.byKey(_cardKey),
      matching: find.byType(FadeTransition),
    );
    expect(
      tester.widget<FadeTransition>(opacity.first).opacity.value,
      allOf(greaterThan(0), lessThan(1)),
    );
    await tester.pump(const Duration(milliseconds: 90));
    await tester.tap(find.byKey(_cardKey));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'large text respects measured header and dock with full live label and focus',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final state = await _mount(tester, scale: 2);
      state.focus.requestFocus();
      await tester.pump();
      await _show(
        tester,
        state.pageContext,
        AppMessage.vaultCredentialChangeFailed,
      );
      await tester.pump(const Duration(milliseconds: 351));
      final card = tester.getRect(find.byKey(_cardKey));
      expect(
        card.top,
        greaterThanOrEqualTo(tester.getRect(find.byKey(_headerKey)).bottom + 8),
      );
      expect(
        card.bottom,
        lessThanOrEqualTo(tester.getRect(find.byKey(_dockKey)).top - 8),
      );
      final label = AppCopy.message(AppMessage.vaultCredentialChangeFailed);
      final node = tester.getSemantics(
        find.bySemanticsIdentifier('vault.toast'),
      );
      expect(node.label, label);
      expect(node.getSemanticsData().flagsCollection.isLiveRegion, isTrue);
      expect(tester.widget<Text>(find.text(label)).maxLines, 2);
      expect(state.focus.hasFocus, isTrue);
      await tester.tap(find.byKey(_cardKey));
      await tester.pumpAndSettle();
      expect(state.focus.hasFocus, isTrue);
      semantics.dispose();
    },
  );

  testWidgets(
    'native cover defers only the latest notice in the same context',
    (tester) async {
      final state = await _mount(tester);
      state.update(enabled: false, covered: true);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await _show(
        tester,
        state.pageContext,
        AppMessage.vaultCredentialChangeFailed,
      );
      await _show(tester, state.pageContext, AppMessage.vaultCredentialChanged);
      expect(find.byKey(_cardKey), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.byKey(_cardKey), findsNothing);
      state.update(enabled: true, covered: false);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 351));
      expect(
        find.text(AppCopy.message(AppMessage.vaultCredentialChanged)),
        findsOneWidget,
      );
      state.update(enabled: false, covered: true);
      await tester.pump();
      await _show(
        tester,
        state.pageContext,
        AppMessage.vaultCredentialChangeFailed,
      );
      state.update(enabled: true, covered: false, newContext: true);
      await tester.pumpAndSettle();
      expect(find.byKey(_cardKey), findsNothing);
    },
  );

  testWidgets('disabled and lifecycle retirement cannot replay an old notice', (
    tester,
  ) async {
    final state = await _mount(tester);
    await _show(tester, state.pageContext, AppMessage.vaultCredentialChanged);
    state.update(enabled: false);
    await tester.pumpAndSettle();
    expect(
      showVaultToast(state.pageContext, AppMessage.vaultCredentialChanged),
      isNull,
    );
    state.update(enabled: true);
    await tester.pumpAndSettle();
    expect(find.byKey(_cardKey), findsNothing);
    await _show(tester, state.pageContext, AppMessage.vaultCredentialChanged);
    for (final lifecycle in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(lifecycle);
    }
    await tester.pump();
    expect(find.byKey(_cardKey), findsNothing);
    for (final lifecycle in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(lifecycle);
    }
    await tester.pumpAndSettle();
    expect(find.byKey(_cardKey), findsNothing);
  });

  testWidgets(
    'route and sheet changes retire notices and reject stale page contexts',
    (tester) async {
      final state = await _mount(tester);
      final oldContext = state.pageContext;
      await _show(tester, oldContext, AppMessage.vaultCredentialChanged);
      state.navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Next page')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(_cardKey), findsNothing);
      expect(
        showVaultToast(oldContext, AppMessage.vaultCredentialChanged),
        isNull,
      );
      state.navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.byKey(_cardKey), findsNothing);
      await _show(tester, state.pageContext, AppMessage.vaultCredentialChanged);
      showModalBottomSheet<void>(
        context: state.pageContext,
        builder: (_) => const SizedBox(height: 150, child: Text('Sheet')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(_cardKey), findsNothing);
      expect(
        showVaultToast(state.pageContext, AppMessage.vaultCredentialChanged),
        isNull,
      );
      state.navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.byKey(_cardKey), findsNothing);
    },
  );

  testWidgets('keyboard viewInsets changes do not rebuild VaultToastHost', (
    tester,
  ) async {
    final media = ValueNotifier<MediaQueryData>(
      const MediaQueryData(
        size: Size(390, 844),
        padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
      ),
    );
    addTearDown(media.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ValueListenableBuilder<MediaQueryData>(
          valueListenable: media,
          builder: (context, data, child) =>
              MediaQuery(data: data, child: child!),
          child: const VaultToastHost(child: SizedBox.expand()),
        ),
      ),
    );
    Stack currentStack() => tester.widget<Stack>(
      find.descendant(
        of: find.byType(VaultToastHost),
        matching: find.byType(Stack),
      ),
    );
    final initialStack = currentStack();
    for (final bottom in [100.0, 240.0, 300.0, 0.0]) {
      media.value = media.value.copyWith(
        viewInsets: EdgeInsets.only(bottom: bottom),
      );
      await tester.pump();
      expect(currentStack(), same(initialStack));
    }
    media.value = media.value.copyWith(
      padding: const EdgeInsets.fromLTRB(0, 47, 0, 20),
    );
    await tester.pump();
    expect(currentStack(), isNot(same(initialStack)));
  });
}
