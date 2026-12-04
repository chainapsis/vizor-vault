import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/design/motion/vault_motion.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_toast.dart';
import 'package:vizor_vault/core/native/toast_timing_client.dart';

class _Timing implements ToastTimingClient {
  const _Timing();
  @override
  Future<Duration> recommendedDuration() async => vaultToastDuration;
}

class _CachedSection extends StatefulWidget {
  const _CachedSection({
    super.key,
    required this.headerHeight,
    required this.dockTop,
    required this.headerKey,
  });

  final double headerHeight;
  final double dockTop;
  final Key headerKey;

  @override
  State<_CachedSection> createState() => _CachedSectionState();
}

class _CachedSectionState extends State<_CachedSection> {
  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: VaultToastAnchor(
          child: SizedBox(key: widget.headerKey, height: widget.headerHeight),
        ),
      ),
      Positioned(
        top: widget.dockTop,
        left: 0,
        right: 0,
        child: const VaultToastAnchor(
          edge: VaultToastEdge.dock,
          child: SizedBox(height: 64),
        ),
      ),
    ],
  );
}

void main() {
  for (final crampedInactiveDock in [false, true]) {
    testWidgets(
      'cached section anchors cannot move or hide an active toast dock=$crampedInactiveDock',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final index = ValueNotifier(0);
        addTearDown(index.dispose);
        final active = GlobalKey<_CachedSectionState>();
        final cached = GlobalKey<_CachedSectionState>();
        const activeHeader = ValueKey('active-header');
        late BuildContext routeContext;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: VaultToastHost(
              timingClient: const _Timing(),
              child: Builder(
                builder: (context) => Navigator(
                  observers: [VaultToastHost.observerOf(context)!],
                  onGenerateRoute: (_) => MaterialPageRoute<void>(
                    builder: (context) {
                      routeContext = context;
                      return ValueListenableBuilder<int>(
                        valueListenable: index,
                        builder: (context, selected, _) => VaultSectionStack(
                          index: selected,
                          children: [
                            _CachedSection(
                              key: active,
                              headerHeight: 72,
                              dockTop: 760,
                              headerKey: activeHeader,
                            ),
                            _CachedSection(
                              key: cached,
                              headerHeight: 300,
                              dockTop: crampedInactiveDock ? 340 : 700,
                              headerKey: const ValueKey('cached-header'),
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
        await tester.pumpAndSettle();
        final activeState = active.currentState;
        final cachedState = cached.currentState;
        expect(activeState, isNotNull);
        expect(cachedState, isNotNull);
        index.value = 1;
        await tester.pumpAndSettle();
        expect(active.currentState, same(activeState));
        expect(cached.currentState, same(cachedState));
        index.value = 0;
        await tester.pumpAndSettle();
        expect(active.currentState, same(activeState));
        expect(cached.currentState, same(cachedState));
        expect(find.byKey(activeHeader), findsOneWidget);
        expect(find.byKey(const ValueKey('cached-header')), findsNothing);

        expect(
          showVaultToast(routeContext, AppMessage.vaultCredentialChangeFailed),
          isNotNull,
        );
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 351));
        final card = find.byKey(const ValueKey('vault-toast-card'));
        expect(card, findsOneWidget);
        final bounds = tester.getRect(card);
        expect(bounds.top, tester.getRect(find.byKey(activeHeader)).bottom + 8);
        expect(bounds.bottom, lessThanOrEqualTo(760 - 8));
        await tester.tap(card);
        await tester.pumpAndSettle();
      },
    );
  }
}
