/// A native owner's captured presentation budget. Untimed is explicit and does
/// not mean an absent owner, an expired budget, or unlimited protected work.
sealed class QrLifetime {
  const QrLifetime();

  factory QrLifetime.fromNative(Object? value) {
    if (value is! Map) throw const FormatException('Invalid QR lifetime');
    if (value.length == 1 && value['kind'] == 'untimed') {
      return const UntimedQrLifetime();
    }
    final remaining = value['remainingMs'];
    if (value.length == 2 && value['kind'] == 'timed' && remaining is int) {
      if (remaining > 0 && remaining <= 300000) {
        return TimedQrLifetime(Duration(milliseconds: remaining));
      }
    }
    throw const FormatException('Invalid QR lifetime');
  }

  Duration? get remaining;
  Map<String, Object> toNative();
}

final class UntimedQrLifetime extends QrLifetime {
  const UntimedQrLifetime();

  @override
  Duration? get remaining => null;

  @override
  Map<String, Object> toNative() => const {'kind': 'untimed'};
}

final class TimedQrLifetime extends QrLifetime {
  const TimedQrLifetime(this.remaining);

  @override
  final Duration remaining;

  @override
  Map<String, Object> toNative() => {
    'kind': 'timed',
    'remainingMs': remaining.inMilliseconds,
  };
}
