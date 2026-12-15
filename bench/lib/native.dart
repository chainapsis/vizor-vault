import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

typedef Reply = Map<String, dynamic>;

class NativeBench {
  NativeBench(this.library);
  final DynamicLibrary library;

  late final _call = library
      .lookupFunction<
        Pointer<Utf8> Function(Pointer<Utf8>, IntPtr),
        Pointer<Utf8> Function(Pointer<Utf8>, int)
      >('qr_bench');
  late final _free = library
      .lookupFunction<
        Void Function(Pointer<Utf8>),
        void Function(Pointer<Utf8>)
      >('qr_bench_free');

  Reply call(String command) {
    if (!kDebugMode) throw UnsupportedError('Debug only');
    if (command.length > 4104 || !command.codeUnits.every((c) => c < 128)) {
      return {'error': 'frame length or encoding'};
    }
    final input = command.toNativeUtf8();
    try {
      final output = _call(input, command.length);
      if (output == nullptr) return {'error': 'native result'};
      try {
        return jsonDecode(output.toDartString()) as Reply;
      } finally {
        _free(output);
      }
    } finally {
      malloc.free(input);
    }
  }
}

final _engine = NativeBench(
  Platform.isAndroid
      ? DynamicLibrary.open('libvault_qr_bench.so')
      : DynamicLibrary.process(),
);

// Serialize before spawning isolates. Their native mutex alone cannot
// guarantee that a delayed scan runs before the reset submitted after it.
final _commands = NativeCommandQueue(
  (command) => Isolate.run(() => _engine.call(command)),
);

Future<Reply> invoke(String command) => _commands.submit(command);

class NativeCommandQueue {
  NativeCommandQueue(this._execute);

  final Future<Reply> Function(String) _execute;
  Future<void> _tail = Future<void>.value();

  Future<Reply> submit(String command) async {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    await previous;
    try {
      return await _execute(command);
    } finally {
      // Report failures to the caller while still allowing reset to run.
      done.complete();
    }
  }
}
