import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaultbench/native.dart';

void main() {
  test('reset waits for a delayed scan and precedes the next trial', () async {
    final scan = Completer<Reply>();
    final reset = Completer<Reply>();
    final started = <String>[];
    final queue = NativeCommandQueue((command) async {
      started.add(command);
      return switch (command) {
        'scan old' => scan.future,
        'reset' => reset.future,
        _ => {'pending': true},
      };
    });

    final old = queue.submit('scan old');
    final cleared = queue.submit('reset');
    final next = queue.submit('scan new');
    await Future<void>.delayed(Duration.zero);
    expect(started, ['scan old']);

    scan.complete({'review': 'old'});
    expect(await old, {'review': 'old'});
    await Future<void>.delayed(Duration.zero);
    expect(started, ['scan old', 'reset']);

    reset.complete({'idle': true});
    expect(await cleared, {'idle': true});
    expect(await next, {'pending': true});
    expect(started, ['scan old', 'reset', 'scan new']);
  });

  test(
    'a failed isolate reports its error and releases the queued reset',
    () async {
      final queue = NativeCommandQueue((command) async {
        if (command == 'scan') throw StateError('scan failed');
        return {'idle': true};
      });
      final failed = queue.submit('scan');
      final reset = queue.submit('reset');
      await expectLater(failed, throwsStateError);
      expect(await reset, {'idle': true});
    },
  );
}
