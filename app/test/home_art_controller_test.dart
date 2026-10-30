import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/home_art.dart';
import 'package:vault/data/home_art_store.dart';
import 'package:vault/ui/home_art_controller.dart';

class _Store implements HomeArtStore {
  HomeArt value = HomeArt.ronin;
  int reads = 0;
  final writes = <HomeArt>[];
  Completer<HomeArt>? readGate;
  Completer<void>? writeGate;
  bool readFails = false, writeFails = false;
  @override
  Future<HomeArt> read() async {
    reads++;
    if (readFails) throw StateError('private store detail');
    return readGate == null ? value : readGate!.future;
  }

  @override
  Future<void> write(HomeArt next) async {
    writes.add(next);
    if (writeGate != null) await writeGate!.future;
    if (writeFails) throw StateError('private store detail');
    value = next;
  }
}

void main() {
  test(
    'context invalidation fences late reads and defaults a new generation',
    () async {
      final store = _Store()..readGate = Completer<HomeArt>();
      var allowed = true;
      final controller = HomeArtController(store, canUse: () => allowed);
      addTearDown(controller.dispose);
      final old = controller.load();
      allowed = false;
      controller.invalidate();
      store.readGate!.complete(HomeArt.seer);
      await old;
      expect(controller.value, HomeArt.letter);
      expect(controller.loaded, isFalse);
      expect(await controller.select(HomeArt.camp), isFalse);
      expect(store.writes, isEmpty);
      store
        ..readGate = null
        ..value = HomeArt.letter;
      allowed = true;
      await controller.load();
      expect(controller.loaded, isTrue);
      expect(controller.value, HomeArt.letter);
    },
  );

  test('late write ACK cannot publish in a replacement context', () async {
    final store = _Store()..writeGate = Completer<void>();
    final controller = HomeArtController(store);
    addTearDown(controller.dispose);
    await controller.load();
    final saving = controller.select(HomeArt.seer);
    controller.invalidate();
    expect(controller.busy, isTrue);
    expect(await controller.select(HomeArt.camp), isFalse);
    // The native generation fence rejects a revoked in-flight write.
    store.writeFails = true;
    store.value = HomeArt.letter;
    store.writeGate!.complete();
    expect(await saving, isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(controller.value, HomeArt.letter);
    expect(controller.loaded, isTrue);
  });

  test(
    'preserved paint reloads from native and failed refresh needs a write ACK',
    () async {
      final store = _Store();
      final controller = HomeArtController(store);
      addTearDown(controller.dispose);
      await controller.load();
      controller.invalidate(preservePresentation: true);
      expect(controller.value, HomeArt.ronin);
      expect(controller.loaded, isFalse);
      await controller.load();
      store.readFails = true;
      await controller.load(refresh: true);
      expect(controller.loaded, isFalse);
      expect(await controller.select(HomeArt.ronin), isTrue);
      expect(store.writes, [HomeArt.ronin]);
    },
  );

  test(
    'read publishes its acknowledged value once and concurrent reads coalesce',
    () async {
      final store = _Store()..readGate = Completer<HomeArt>();
      final controller = HomeArtController(store);
      addTearDown(controller.dispose);
      final changes = <HomeArt>[];
      var previous = controller.value;
      controller.addListener(() {
        if (controller.value != previous) changes.add(controller.value);
        previous = controller.value;
      });
      expect(controller.value, HomeArt.letter);
      expect(controller.loaded, isFalse);
      final load = controller.load();
      await controller.load();
      expect(controller.busy, isTrue);
      expect(store.reads, 1);
      expect(controller.loaded, isFalse);
      store.readGate!.complete(HomeArt.dragon);
      await load;
      expect(controller.value, HomeArt.dragon);
      expect(controller.loaded, isTrue);
      expect(controller.busy, isFalse);
      expect(changes, [HomeArt.dragon]);
      await controller.load();
      expect(store.reads, 1);
    },
  );

  test('failed read stays unacknowledged and supports retry or explicit replacement', () async {
    final store = _Store()..readFails = true;
    final controller = HomeArtController(store);
    addTearDown(controller.dispose);
    await controller.load();
    expect(controller.loaded, isFalse);
    expect(controller.busy, isFalse);
    expect(controller.value, HomeArt.letter);
    store.readFails = false;
    await controller.load();
    expect(controller.value, HomeArt.ronin);
    expect(controller.loaded, isTrue);
    final replacementStore = _Store()..readFails = true;
    final replacement = HomeArtController(replacementStore);
    addTearDown(replacement.dispose);
    await replacement.load();
    expect(await replacement.select(HomeArt.camp), isTrue);
    expect(replacement.loaded, isTrue);
    expect(replacementStore.value, HomeArt.camp);
  });

  test(
    'write acknowledgement is required and overlapping writes are rejected',
    () async {
      final store = _Store()..writeGate = Completer<void>();
      final controller = HomeArtController(store);
      addTearDown(controller.dispose);
      await controller.load();
      final values = <HomeArt>[];
      var previous = controller.value;
      controller.addListener(() {
        if (controller.value != previous) values.add(controller.value);
        previous = controller.value;
      });
      final saving = controller.select(HomeArt.seer);
      expect(controller.busy, isTrue);
      expect(controller.value, HomeArt.ronin);
      expect(await controller.select(HomeArt.dragon), isFalse);
      expect(await controller.resetToDefault(), isFalse);
      await controller.load();
      expect(store.writes, [HomeArt.seer]);
      store.writeGate!.complete();
      expect(await saving, isTrue);
      expect(controller.value, HomeArt.seer);
      expect(values, [HomeArt.seer]);
      expect(controller.busy, isFalse);
    },
  );

  test('failed save preserves committed choice and can retry', () async {
    final store = _Store()..writeFails = true;
    final controller = HomeArtController(store);
    addTearDown(controller.dispose);
    await controller.load();
    expect(await controller.select(HomeArt.warden), isFalse);
    expect(controller.value, HomeArt.ronin);
    expect(store.value, HomeArt.ronin);
    expect(controller.busy, isFalse);
    store.writeFails = false;
    expect(await controller.select(HomeArt.warden), isTrue);
    expect(controller.value, HomeArt.warden);
    expect(store.writes, [HomeArt.warden, HomeArt.warden]);
  });

  test('default reset persists even before a read and is idempotent after acknowledgement', () async {
    final store = _Store();
    final controller = HomeArtController(store);
    addTearDown(controller.dispose);
    expect(await controller.resetToDefault(), isTrue);
    expect(store.value, HomeArt.defaultValue);
    expect(store.writes, [HomeArt.letter]);
    expect(controller.loaded, isTrue);
    expect(await controller.resetToDefault(), isTrue);
    expect(store.writes, [HomeArt.letter]);
  });

  test('dispose fences pending read and write completion', () async {
    final readStore = _Store()..readGate = Completer<HomeArt>();
    final reading = HomeArtController(readStore);
    final load = reading.load();
    reading.dispose();
    readStore.readGate!.complete(HomeArt.camp);
    await load;
    expect(reading.value, HomeArt.letter);
    expect(reading.loaded, isFalse);
    final writeStore = _Store()..writeGate = Completer<void>();
    final writing = HomeArtController(writeStore);
    final save = writing.select(HomeArt.seer);
    writing.dispose();
    writeStore.writeGate!.complete();
    expect(await save, isFalse);
    expect(writing.value, HomeArt.letter);
    expect(await writing.resetToDefault(), isFalse);
  });

  testWidgets(
    'scope directly exposes the controller and rebuilds on acknowledgement',
    (t) async {
      final store = _Store();
      final controller = HomeArtController(store);
      addTearDown(controller.dispose);
      await controller.load();
      await t.pumpWidget(
        MaterialApp(
          home: HomeArtScope(
            controller: controller,
            child: Builder(
              builder: (context) {
                expect(
                  identical(HomeArtScope.maybeOf(context), controller),
                  isTrue,
                );
                return Text(HomeArtScope.maybeOf(context)!.value.name);
              },
            ),
          ),
        ),
      );
      expect(find.text('ronin'), findsOneWidget);
      await controller.select(HomeArt.dragon);
      await t.pump();
      expect(find.text('dragon'), findsOneWidget);
    },
  );
}
