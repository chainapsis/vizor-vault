import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/features/settings/native/app_appearance_client.dart';
import 'package:vizor_vault/features/settings/state/app_appearance_controller.dart';

final class _Client implements AppAppearanceClient {
  AppAppearance value = AppAppearance.system;
  Completer<AppAppearance>? pendingRead;
  Completer<AppAppearance>? pendingWrite;
  bool loseWriteReply = false;
  Object? readError;
  int writes = 0;
  @override
  Future<AppAppearance> read() async {
    if (readError case final error?) throw error;
    return pendingRead == null ? value : pendingRead!.future;
  }

  @override
  Future<AppAppearance> write(AppAppearance mode) async {
    writes++;
    value = mode;
    if (loseWriteReply) throw StateError('synthetic lost reply');
    if (pendingWrite case final reply?) return reply.future;
    return value;
  }
}

void main() {
  test('a failed re-read retains the confirmed selection', () async {
    final client = _Client()..value = AppAppearance.dark;
    final controller = AppAppearanceController(client);
    addTearDown(controller.dispose);
    await controller.load();
    client.readError = StateError('synthetic unavailable');
    await controller.load();
    expect(controller.selection, AppAppearance.dark);
    expect(controller.ready, isTrue);
    expect(controller.failure, AppAppearanceFailure.read);
  });

  testWidgets(
    'an unanswered save is bounded and reads back without repeating the write',
    (tester) async {
      final reply = Completer<AppAppearance>();
      final client = _Client()..pendingWrite = reply;
      final controller = AppAppearanceController(client);
      addTearDown(controller.dispose);
      await controller.load();
      final saving = controller.set(AppAppearance.dark);
      await tester.pump(const Duration(seconds: 2));
      expect(await saving, isFalse);
      expect(client.writes, 1);
      expect(controller.busy, isFalse);
      expect(controller.selection, AppAppearance.dark);
      reply.complete(AppAppearance.light);
      await tester.pump();
      expect(controller.selection, AppAppearance.dark);
    },
  );

  test(
    'an initial public read error starts in System and remains retryable',
    () async {
      final client = _Client()..readError = StateError('synthetic unavailable');
      final controller = AppAppearanceController(client);
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.ready, isTrue);
      expect(controller.selection, AppAppearance.system);
      expect(controller.failure, AppAppearanceFailure.read);
      client.readError = null;
      client.value = AppAppearance.dark;
      await controller.load();
      expect(controller.selection, AppAppearance.dark);
      expect(controller.failure, isNull);
    },
  );

  testWidgets(
    'an unanswered read starts in System and ignores its late reply',
    (tester) async {
      final reply = Completer<AppAppearance>();
      final client = _Client()..pendingRead = reply;
      final controller = AppAppearanceController(client);
      addTearDown(controller.dispose);
      final loading = controller.load();
      await tester.pump(const Duration(seconds: 2));
      final readyAfterDeadline = controller.ready;
      reply.complete(AppAppearance.dark);
      await loading;
      expect(readyAfterDeadline, isTrue);
      expect(controller.selection, AppAppearance.system);
      expect(controller.failure, AppAppearanceFailure.read);
    },
  );

  test('first frame readiness waits for the native mode', () async {
    final client = _Client()..pendingRead = Completer<AppAppearance>();
    final controller = AppAppearanceController(client);
    addTearDown(controller.dispose);
    final pending = controller.load();
    expect(controller.ready, isFalse);
    expect(controller.busy, isTrue);
    client.pendingRead!.complete(AppAppearance.dark);
    await pending;
    expect(controller.ready, isTrue);
    expect(controller.themeMode, ThemeMode.dark);
  });

  test(
    'all modes persist and a fresh controller reads the same app preference',
    () async {
      final client = _Client();
      for (final mode in AppAppearance.values) {
        final controller = AppAppearanceController(client);
        await controller.load();
        expect(await controller.set(mode), isTrue);
        final fresh = AppAppearanceController(client);
        await fresh.load();
        expect(fresh.selection, mode);
        controller.dispose();
        fresh.dispose();
      }
    },
  );

  test(
    'a lost write reply reads back once without repeating the write',
    () async {
      final client = _Client()..loseWriteReply = true;
      final controller = AppAppearanceController(client);
      addTearDown(controller.dispose);
      await controller.load();
      expect(await controller.set(AppAppearance.dark), isFalse);
      expect(client.writes, 1);
      expect(controller.selection, AppAppearance.dark);
      expect(controller.failure, AppAppearanceFailure.save);
    },
  );

  test('disposal discards an in-flight read', () async {
    final client = _Client()..pendingRead = Completer<AppAppearance>();
    final controller = AppAppearanceController(client);
    final pending = controller.load();
    controller.dispose();
    client.pendingRead!.complete(AppAppearance.dark);
    await pending;
    expect(controller.selection, isNull);
  });
}
