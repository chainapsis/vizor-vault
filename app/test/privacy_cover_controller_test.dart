import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';

import 'support/credential_operation_actor.dart';

import 'package:vizor_vault/core/design/theme/app_theme.dart';

const first = PrivacyCover(1, 1, PrivacyState.locked);
const next = PrivacyCover(2, 2, PrivacyState.open);
void main() {
  late CredentialOperationActor native;
  late PrivacyCoverController privacy;
  int cleared = 0, released = 0;
  setUp(() {
    native = CredentialOperationActor();
    cleared = 0;
    released = 0;
    privacy = PrivacyCoverController(
      native,
      clearInput: () => cleared++,
      released: () => released++,
    );
  });
  tearDown(() async {
    privacy.dispose();
    await native.dispose();
  });
  test(
    'a settled public lock updates selection without covering PIN or Home',
    () async {
      const opened = PrivacyCover(3, 2, PrivacyState.open);
      native.covers.add(opened);
      await privacy.acknowledgeFrame(opened);
      native.covers.add(const PrivacyCover.settledLock(5, 3));
      expect(privacy.current!.selectionEpoch, 3);
      expect(privacy.covered, isFalse);
      native.covers.add(const PrivacyCover(5, 3, PrivacyState.open));
      expect(privacy.current!.state, PrivacyState.open);
      expect(privacy.covered, isFalse);
      expect(cleared, 1);
      expect(native.readyCalls, [opened]);
      const shade = PrivacyCover(6, 3, PrivacyState.open);
      native.covers.add(shade);
      native.covers.add(const PrivacyCover.settledLock(5, 3));
      expect(privacy.current, shade);
      expect(privacy.covered, isTrue);
      expect(cleared, 2);
    },
  );

  test('a settlement cannot release a pending OS cover', () async {
    native.covers.add(first);
    native.covers.add(const PrivacyCover.settledLock(3, 2));
    await privacy.acknowledgeFrame(first);
    expect(privacy.covered, isTrue);
    expect(native.readyCalls, isEmpty);
    expect(released, 0);
  });

  test('only the current opaque frame can release a cover', () async {
    native.covers.add(first);
    native.covers.add(next);
    await privacy.acknowledgeFrame(first);
    expect(native.readyCalls, isEmpty);
    expect(privacy.covered, isTrue);
    await privacy.acknowledgeFrame(next);
    expect(privacy.covered, isFalse);
    expect(released, 1);
    expect(cleared, 2);
  });
  test(
    'late ready reply cannot uncover a successor or an inactive app',
    () async {
      final pending = Completer<PrivacyReadyResult>();
      native.onReady = (_) => pending.future;
      native.covers.add(first);
      final ready = privacy.acknowledgeFrame(first);
      native.covers.add(next);
      privacy.setForeground(false);
      pending.complete(const PrivacyReleased());
      await ready;
      expect(privacy.covered, isTrue);
      expect(released, 0);
    },
  );
  test('unsafe waits for native publication; stale switches to its authoritative tuple', () async {
    native.onReady = (_) async => const PrivacyUnsafe();
    native.covers.add(first);
    await privacy.acknowledgeFrame(first);
    expect(privacy.covered, isTrue);
    expect(native.readyCalls, hasLength(1));
    native.onReady = (_) async => const PrivacyStale(next);
    native.covers.add(first);
    await privacy.acknowledgeFrame(first);
    expect(privacy.current, next);
    expect(privacy.covered, isTrue);
    native.onReady = null;
    await privacy.acknowledgeFrame(next);
    expect(privacy.covered, isFalse);
  });
  test('ordinary unlock updates the fact without installing a cover or waiting for ready', () async {
    native.covers.add(first);
    await privacy.acknowledgeFrame(first);
    native.covers.add(const PrivacyCover(1, 1, PrivacyState.open));
    expect(privacy.current!.state, PrivacyState.open);
    expect(privacy.covered, isFalse);
    expect(native.readyCalls, hasLength(1));
    expect(cleared, 1);
    native.covers.add(
      first,
    ); // Cannot regress open to locked at the same epoch.
    expect(privacy.current!.state, PrivacyState.open);
  });
  test(
    'input cleanup failure permanently blocks ready even after later tuples',
    () async {
      privacy.dispose();
      privacy = PrivacyCoverController(
        native,
        clearInput: () => throw StateError('synthetic cleanup'),
      );
      native.covers.add(first);
      native.covers.add(next);
      await privacy.acknowledgeFrame(next);
      expect(privacy.covered, isTrue);
      expect(native.readyCalls, isEmpty);
    },
  );
  testWidgets(
    'one global host hides underlying semantics until a matching frame releases',
    (tester) async {
      final semantics = tester.ensureSemantics();
      native.onReady = (_) async => const PrivacyUnsafe();
      native.covers.add(first);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: AppPrivacyHost(
            privacy: privacy,
            lockFailure: false,
            child: const Scaffold(body: Text('Private route')),
          ),
        ),
      );
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
      expect(find.bySemanticsLabel('Private route'), findsNothing);
      expect(native.readyCalls, hasLength(1));
      native.onReady = null;
      native.covers.add(first); // Native safe publication can reuse the tuple.
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
      expect(privacy.covered, isFalse);
      expect(find.bySemanticsLabel('Private route'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
    },
  );
  for (final state in [
    PrivacyState.lockUnconfirmed,
    PrivacyState.unavailable,
  ]) {
    testWidgets('privacy host distinguishes pending Lock from $state', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      native.onReady = (_) async => const PrivacyUnsafe();
      native.covers.add(PrivacyCover(2, 1, state));
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: AppPrivacyHost(
            privacy: privacy,
            lockFailure: state == PrivacyState.unavailable,
            child: const Scaffold(body: Text('Private route')),
          ),
        ),
      );
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
      final screen = tester.widget<WalletEntryPublicScreen>(
        find.byType(WalletEntryPublicScreen),
      );
      expect(
        screen.state,
        state == PrivacyState.lockUnconfirmed
            ? WalletEntryPublicState.waiting
            : WalletEntryPublicState.lockFailure,
      );
      expect(privacy.covered, isTrue);
      expect(find.bySemanticsLabel('Private route'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
    });
  }
}
