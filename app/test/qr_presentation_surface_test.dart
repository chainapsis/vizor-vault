import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/qr/widgets/qr_presentation_surface.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  tearDown(() async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  for (final role in ['account', 'response']) {
    testWidgets('$role QR stays acquired without touch beyond 120 seconds', (
      tester,
    ) async {
      final service = _RecordingQrPresentationService();
      await tester.pumpWidget(_app(service: service, id: role));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 121));
      expect(_privateQr(), findsOneWidget);
      expect(service.beginIds, [role]);
      expect(service.endIds, isEmpty);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pumpAndSettle();
      expect(service.endIds, [role]);
    });

    testWidgets(
      '$role QR releases on background after 120 seconds without touch',
      (tester) async {
        final service = _RecordingQrPresentationService();
        await tester.pumpWidget(_app(service: service, id: role));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 121));
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await tester.pump();
        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(_privateQr(), findsNothing);
        expect(service.endIds, [role]);
      },
    );
  }

  testWidgets('account role opts out of brightness while response opts in', (
    tester,
  ) async {
    final service = _RecordingQrPresentationService();
    await tester.pumpWidget(
      MaterialApp(
        home: QrPresentationSurface(
          service: service,
          id: 'account',
          boostBrightness: false,
          onUnavailable: (_) {},
          child: const SizedBox(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(service.brightnessRequests, [false]);
    await tester.pumpWidget(
      MaterialApp(
        home: QrPresentationSurface(
          service: service,
          id: 'response',
          boostBrightness: true,
          onUnavailable: (_) {},
          child: const SizedBox(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(service.brightnessRequests, [false, true]);
    expect(service.endIds, ['account']);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('keeps QR out of the tree until native begin succeeds', (
    tester,
  ) async {
    final service = _RecordingQrPresentationService();
    final begin = Completer<void>();
    service.onBegin = (_, _) => begin.future;

    await tester.pumpWidget(_app(service: service));
    await tester.pump();

    expect(service.beginIds, ['qr-a']);
    expect(service.brightnessRequests, [true]);
    expect(_privateQr(), findsNothing);
    expect(
      find.byKey(const ValueKey('qr-presentation-loading')),
      findsOneWidget,
    );

    begin.complete();
    await tester.pumpAndSettle();

    expect(_privateQr(), findsOneWidget);
    expect(service.endIds, isEmpty);
  });

  testWidgets('reports availability only after native begin succeeds', (
    tester,
  ) async {
    final service = _RecordingQrPresentationService();
    final begin = Completer<void>();
    var available = 0;
    service.onBegin = (_, _) => begin.future;

    await tester.pumpWidget(
      _app(service: service, onAvailable: () => available++),
    );
    await tester.pump();
    expect(available, 0);

    begin.complete();
    await tester.pumpAndSettle();
    expect(available, 1);
  });

  testWidgets(
    'does not report availability when background wins before the first paint',
    (tester) async {
      final service = _RecordingQrPresentationService();
      final begin = Completer<void>();
      var available = 0;
      service.onBegin = (_, _) => begin.future;

      await tester.pumpWidget(
        _app(service: service, onAvailable: () => available++),
      );
      await tester.runAsync(() async {
        begin.complete();
        await Future<void>.delayed(Duration.zero);
      });

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();

      expect(available, 0);
      expect(find.byKey(const ValueKey('private-qr')), findsNothing);
    },
  );

  testWidgets(
    'reports only the exact current intent after its first painted frame',
    (tester) async {
      final service = _RecordingQrPresentationService();
      final beginA = Completer<void>();
      var availableA = 0;
      var availableB = 0;
      service.onBegin = (id, _) =>
          id == 'qr-a' ? beginA.future : Future<void>.value();

      await tester.pumpWidget(
        _app(service: service, onAvailable: () => availableA++),
      );
      await tester.runAsync(() async {
        beginA.complete();
        await Future<void>.delayed(Duration.zero);
      });

      await tester.pumpWidget(
        _app(service: service, id: 'qr-b', onAvailable: () => availableB++),
      );
      await tester.pumpAndSettle();

      expect(availableA, 0);
      expect(availableB, 1);
      expect(service.beginIds, ['qr-a', 'qr-b']);
      expect(service.endIds, ['qr-a']);
    },
  );

  testWidgets('late begin after background stays hidden and ends exact lease', (
    tester,
  ) async {
    final service = _RecordingQrPresentationService();
    final firstBegin = Completer<void>();
    service.onBegin = (_, _) => firstBegin.future;

    await tester.pumpWidget(_app(service: service));
    await tester.pump();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(_privateQr(), findsNothing);

    firstBegin.complete();
    await tester.pump();
    await tester.pump();

    expect(_privateQr(), findsNothing);
    expect(service.endIds, ['qr-a']);
  });

  testWidgets('late begin after dispose is cleaned without rendering QR', (
    tester,
  ) async {
    final service = _RecordingQrPresentationService();
    final begin = Completer<void>();
    service.onBegin = (_, _) => begin.future;

    await tester.pumpWidget(_app(service: service));
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    begin.complete();
    await tester.pump();
    await tester.pump();

    expect(_privateQr(), findsNothing);
    expect(service.endIds, ['qr-a']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('id change drains old lease before acquiring the replacement', (
    tester,
  ) async {
    final service = _RecordingQrPresentationService();
    final beginA = Completer<void>();
    final endA = Completer<void>();
    final beginB = Completer<void>();
    service.onBegin = (id, _) => switch (id) {
      'qr-a' => beginA.future,
      'qr-b' => beginB.future,
      _ => throw StateError('unexpected id'),
    };
    service.onEnd = (id) => id == 'qr-a'
        ? endA.future
        : Future<void>.error(StateError('unexpected id'));

    await tester.pumpWidget(_app(service: service));
    await tester.pump();
    await tester.pumpWidget(_app(service: service, id: 'qr-b'));
    expect(_privateQr(), findsNothing);

    beginA.complete();
    await tester.pump();
    expect(service.endIds, ['qr-a']);
    expect(service.beginIds, ['qr-a']);

    endA.complete();
    await tester.pump();
    expect(service.beginIds, ['qr-a', 'qr-b']);
    expect(_privateQr(), findsNothing);

    beginB.complete();
    await tester.pumpAndSettle();
    expect(_privateQr(), findsOneWidget);
  });

  testWidgets('background end is followed by same-route foreground reacquire', (
    tester,
  ) async {
    final service = _RecordingQrPresentationService();

    await tester.pumpWidget(_app(service: service));
    await tester.pump();
    expect(_privateQr(), findsOneWidget);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(_privateQr(), findsNothing);
    expect(service.endIds, ['qr-a']);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(service.beginIds, ['qr-a', 'qr-a']);
    expect(_privateQr(), findsOneWidget);
  });

  testWidgets('begin failure is fail-closed and reports once per intent', (
    tester,
  ) async {
    final service = _RecordingQrPresentationService()
      ..onBegin = (_, _) => Future<void>.error(StateError('private payload'));
    var unavailable = 0;
    final failures = <NativeFailure>[];

    await tester.pumpWidget(
      _app(
        service: service,
        onUnavailable: (failure) {
          unavailable++;
          failures.add(failure);
        },
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(_privateQr(), findsNothing);
    expect(unavailable, 1);
    expect(failures.single.code, 'qr_presentation_unconfirmed');
    expect(service.beginIds, ['qr-a']);
    expect(service.endIds, ['qr-a']);

    await tester.pumpWidget(
      _app(
        service: service,
        onUnavailable: (failure) {
          unavailable++;
          failures.add(failure);
        },
      ),
    );
    await tester.pump();
    expect(unavailable, 1);
    expect(service.beginIds, ['qr-a']);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(unavailable, 2);
    expect(
      failures.map((failure) => failure.code),
      everyElement('qr_presentation_unconfirmed'),
    );
    expect(service.beginIds, ['qr-a', 'qr-a']);
  });

  testWidgets('typed begin failure is reported without replacement', (
    tester,
  ) async {
    const expected = NativeFailure('vault_inactive');
    final service = _RecordingQrPresentationService()
      ..onBegin = (_, _) => Future<void>.error(expected);
    NativeFailure? observed;

    await tester.pumpWidget(
      _app(service: service, onUnavailable: (failure) => observed = failure),
    );
    await tester.pump();
    await tester.pump();

    expect(observed, same(expected));
    expect(service.beginIds, ['qr-a']);
  });

  testWidgets('end failure removes QR and reports once without reacquiring', (
    tester,
  ) async {
    final service = _RecordingQrPresentationService()
      ..onEnd = (_) => Future<void>.error(StateError('private payload'));
    var unavailable = 0;
    NativeFailure? observed;

    await tester.pumpWidget(
      _app(
        service: service,
        onUnavailable: (failure) {
          unavailable++;
          observed = failure;
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(_privateQr(), findsOneWidget);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    expect(_privateQr(), findsNothing);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(_privateQr(), findsNothing);
    await tester.pump();
    expect(unavailable, 1);
    expect(observed?.code, 'qr_presentation_unconfirmed');
    expect(service.endIds, ['qr-a']);

    await tester.pump();
    expect(unavailable, 1);
    expect(service.beginIds, ['qr-a']);
  });

  testWidgets('covered route ends presentation and pop reacquires it', (
    tester,
  ) async {
    final service = _RecordingQrPresentationService();
    final navigatorKey = GlobalKey<NavigatorState>();

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        home: Scaffold(body: _surface(service: service)),
      ),
    );
    await tester.pump();
    expect(_privateQr(), findsOneWidget);

    unawaited(
      navigatorKey.currentState!.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('Cover'))),
      ),
    );
    await tester.pumpAndSettle();
    expect(_privateQr(skipOffstage: false), findsNothing);
    expect(service.endIds, ['qr-a']);

    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(service.beginIds, ['qr-a', 'qr-a']);
    expect(_privateQr(), findsOneWidget);
  });

  testWidgets('disabled TickerMode removes QR and re-enabling reacquires', (
    tester,
  ) async {
    final service = _RecordingQrPresentationService();
    final enabled = ValueNotifier(true);
    addTearDown(enabled.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<bool>(
          valueListenable: enabled,
          builder: (_, value, _) => TickerMode(
            enabled: value,
            child: _surface(service: service),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(_privateQr(), findsOneWidget);

    enabled.value = false;
    await tester.pump();
    expect(_privateQr(skipOffstage: false), findsNothing);
    await tester.pump();
    expect(service.endIds, ['qr-a']);

    enabled.value = true;
    await tester.pump();
    await tester.pump();
    expect(service.beginIds, ['qr-a', 'qr-a']);
    expect(_privateQr(), findsOneWidget);
  });
}

Widget _app({
  required QrPresentationClient service,
  String id = 'qr-a',
  void Function(NativeFailure failure)? onUnavailable,
  VoidCallback? onAvailable,
}) => MaterialApp(
  home: Scaffold(
    body: _surface(
      service: service,
      id: id,
      onUnavailable: onUnavailable,
      onAvailable: onAvailable,
    ),
  ),
);

Widget _surface({
  required QrPresentationClient service,
  String id = 'qr-a',
  void Function(NativeFailure failure)? onUnavailable,
  VoidCallback? onAvailable,
}) => QrPresentationSurface(
  service: service,
  id: id,
  onUnavailable: onUnavailable ?? (_) {},
  onAvailable: onAvailable,
  child: const ColoredBox(key: ValueKey('private-qr'), color: Colors.black),
);

Finder _privateQr({bool skipOffstage = true}) =>
    find.byKey(const ValueKey('private-qr'), skipOffstage: skipOffstage);

final class _RecordingQrPresentationService implements QrPresentationClient {
  final List<String> beginIds = [];
  final List<bool> brightnessRequests = [];
  final List<String> endIds = [];
  Future<void> Function(String id, bool boostBrightness)? onBegin;
  Future<void> Function(String id)? onEnd;

  @override
  Future<void> begin(String id, {bool boostBrightness = true}) {
    beginIds.add(id);
    brightnessRequests.add(boostBrightness);
    return onBegin?.call(id, boostBrightness) ?? Future<void>.value();
  }

  @override
  Future<void> end(String id) {
    endIds.add(id);
    return onEnd?.call(id) ?? Future<void>.value();
  }
}
