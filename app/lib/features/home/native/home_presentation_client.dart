import 'package:flutter/services.dart';

final class HomeRotation {
  const HomeRotation({
    required this.x,
    required this.y,
    required this.timestamp,
  }) : isReset = false;
  const HomeRotation.reset() : x = 0, y = 0, timestamp = 0, isReset = true;
  final double x, y, timestamp;
  final bool isReset;

  factory HomeRotation.parse(Object? value) {
    if (value is! Map || value['version'] is! int || value['version'] != 1) {
      throw const FormatException('Invalid Home motion sample');
    }
    if (value.length == 2 && value['reset'] == true) {
      return const HomeRotation.reset();
    }
    if (value.length != 5 ||
        !value.keys.every(
          const {'version', 'x', 'y', 'z', 'timestamp'}.contains,
        )) {
      throw const FormatException('Invalid Home motion sample');
    }
    double number(String key) {
      final n = value[key];
      if (n is! num || !n.toDouble().isFinite) {
        throw const FormatException('Invalid Home motion value');
      }
      return n.toDouble();
    }

    number('z');
    return HomeRotation(
      x: number('x'),
      y: number('y'),
      timestamp: number('timestamp'),
    );
  }
}

abstract interface class HomePresentationClient {
  Future<bool> prepare();
  Stream<HomeRotation> get rotations;
  Future<void> playUnlock();
  Future<void> stop();
}

/// Public visual effects. Never carries wallet data.
final class PlatformHomePresentationClient implements HomePresentationClient {
  static final instance = PlatformHomePresentationClient();
  static const channel = MethodChannel(
    'com.keplr.vizor.vault/home_presentation',
  );
  static const motion = EventChannel('com.keplr.vizor.vault/home_motion');
  static const _version = {'version': 1};

  @override
  Future<bool> prepare() async {
    final value = await channel.invokeMethod<Object?>('prepare', _version);
    if (value is! Map ||
        value.length != 2 ||
        (value['version'] is! int || value['version'] != 1) ||
        value['gyroscope'] is! bool) {
      throw const FormatException('Invalid Home effects reply');
    }
    return value['gyroscope'] as bool;
  }

  @override
  Stream<HomeRotation> get rotations =>
      motion.receiveBroadcastStream(_version).map(HomeRotation.parse);

  @override
  Future<void> playUnlock() => _command('sound');

  @override
  Future<void> stop() => _command('stop');

  Future<void> backgroundHome() => _command('backgroundHome');

  Future<void> _command(String method) async {
    final value = await channel.invokeMethod<Object?>(method, _version);
    if (value is! Map ||
        value.length != 1 ||
        (value['version'] is! int || value['version'] != 1)) {
      throw const FormatException('Invalid Home effects acknowledgement');
    }
  }
}
