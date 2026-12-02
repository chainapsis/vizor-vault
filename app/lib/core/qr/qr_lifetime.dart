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

/// Local projection of one native presentation lifetime onto a monotonic clock.
///
/// The policy and its absolute deadline travel together. Keeping a budget does
/// not keep native authority alive, and a later native sample can only tighten
/// the captured deadline. An absent budget remains distinct from Untimed.
final class QrPresentationBudget {
  const QrPresentationBudget._(this.lifetime, this.deadline);

  factory QrPresentationBudget.capture(
    QrLifetime lifetime, {
    required Duration now,
    Duration? capturedDeadline,
  }) => QrPresentationBudget._(lifetime, switch (lifetime) {
    UntimedQrLifetime() => null,
    TimedQrLifetime(:final remaining) => capturedDeadline ?? now + remaining,
  });

  final QrLifetime lifetime;
  final Duration? deadline;

  bool get isTimed => lifetime is TimedQrLifetime;

  bool isLive(Duration now) => deadline == null || now < deadline!;

  Duration? remainingAt(Duration now) {
    final end = deadline;
    if (end == null) return null;
    final remaining = end - now;
    return remaining.isNegative ? Duration.zero : remaining;
  }

  /// Returns null when the native owner changed its captured Timed/Untimed
  /// policy. Sampling or redisplay cannot change that policy or renew a timer.
  QrPresentationBudget? constrainedBy(QrPresentationBudget maximum) {
    if (isTimed != maximum.isTimed) return null;
    if (!isTimed) return this;
    final end = deadline! < maximum.deadline! ? deadline! : maximum.deadline!;
    return QrPresentationBudget._(lifetime, end);
  }

  QrPresentationBudget? tighten(QrLifetime sample, {required Duration now}) =>
      constrainedBy(QrPresentationBudget.capture(sample, now: now));
}
