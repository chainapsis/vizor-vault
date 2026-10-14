import 'dart:math' as math;
import 'dart:ui';

/// Bounded, content-free timing samples for the separate rendering diagnostic.
/// The product entry point does not import this library.
class FrameWindow {
  static const capacity = 240;
  final _frames = <int, FrameTiming>{};
  final _observed = <int>{};
  int _observedCount = 0;
  int? start;
  int? end;

  void observe(int rawFrameStart) {
    start ??= rawFrameStart;
    if (_observed.add(rawFrameStart)) _observedCount++;
    if (_observed.length > capacity) _observed.remove(_observed.first);
  }

  void add(Iterable<FrameTiming> timings) {
    for (final timing in timings) {
      final key = timing.timestampInMicroseconds(FramePhase.buildStart);
      _frames[key] = timing;
      if (_frames.length > capacity) _frames.remove(_frames.keys.first);
    }
  }

  Map<String, Object?> summary({required double refreshRate}) {
    final selected = start == null || end == null
        ? <FrameTiming>[]
        : _frames.values.where((timing) {
            final at = timing.timestampInMicroseconds(FramePhase.buildStart);
            return at >= start! && at <= end!;
          }).toList();
    final budget = refreshRate > 0 ? 1000000 / refreshRate : null;
    final builds = selected.map((frame) => frame.buildDuration.inMicroseconds);
    final rasters = selected.map(
      (frame) => frame.rasterDuration.inMicroseconds,
    );
    final spans = selected.map((frame) => frame.totalSpan.inMicroseconds);
    final frameStarts = selected
        .map((frame) => frame.timestampInMicroseconds(FramePhase.buildStart))
        .toSet();
    final vsyncs = selected
        .map((frame) => frame.timestampInMicroseconds(FramePhase.vsyncStart))
        .toSet();
    final matched = _observed.intersection(frameStarts).length;
    final complete = _observedCount > 0 && matched == _observedCount;
    final ordered = vsyncs.toList()..sort();
    final gaps = [
      for (var index = 1; index < ordered.length; index++)
        ordered[index] - ordered[index - 1],
    ];
    return {
      'status': selected.isEmpty
          ? 'missing-frame-evidence'
          : complete
          ? 'timings-recorded'
          : 'partial-frame-evidence',
      'bufferedFrames': _frames.length,
      'bufferedObservedFrames': _observed.length,
      'observedFrameCount': _observedCount,
      'matchedObservedFrameCount': matched,
      'timingCoverage': complete
          ? 'complete-observed-window'
          : 'partial-or-missing',
      'windowFramePhase': 'buildStart',
      'sampleCount': selected.length,
      'observedWindowMs': start == null || end == null
          ? null
          : (end! - start!) / 1000,
      'refreshRateHz': refreshRate > 0 ? refreshRate : null,
      'frameBudgetMs': budget == null ? null : budget / 1000,
      if (selected.isNotEmpty) ...{
        'buildMs': _distribution(builds),
        'rasterMs': _distribution(rasters),
        'totalSpanMs': _distribution(spans),
        if (gaps.isNotEmpty) 'vsyncGapMs': _distribution(gaps),
        'buildOverBudget': budget == null
            ? null
            : builds.where((duration) => duration > budget).length,
        'rasterOverBudget': budget == null
            ? null
            : rasters.where((duration) => duration > budget).length,
      },
    };
  }

  Map<String, double> _distribution(Iterable<int> values) {
    final sorted = values.toList()..sort();
    double at(double quantile) =>
        sorted[math.max(0, (sorted.length * quantile).ceil() - 1)] / 1000;
    return {'p50': at(.5), 'p95': at(.95), 'max': sorted.last / 1000};
  }
}
