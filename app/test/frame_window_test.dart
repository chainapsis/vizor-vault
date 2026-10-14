import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:seal/probes/frame_window.dart';

FrameTiming frame(
  int at, {
  int build = 2000,
  int raster = 3000,
  int vsyncOverhead = 0,
}) => FrameTiming(
  vsyncStart: at - vsyncOverhead,
  buildStart: at,
  buildFinish: at + build,
  rasterStart: at + build,
  rasterFinish: at + build + raster,
  rasterFinishWallTime: 0,
);

void main() {
  test(
    'only observed window samples count and duplicate batches do not inflate',
    () {
      final window = FrameWindow()
        ..observe(100000)
        ..observe(120000)
        ..observe(160000)
        ..end = 160000;
      final repeated = frame(120000, build: 20000, raster: 18000);
      window.add([
        frame(90000),
        frame(100000),
        repeated,
        frame(160000),
        frame(170000),
      ]);
      window.add([repeated]);
      final report = window.summary(refreshRate: 60);
      expect(report['sampleCount'], 3);
      expect(report['status'], 'timings-recorded');
      expect(report['timingCoverage'], 'complete-observed-window');
      expect(report['observedWindowMs'], 60);
      expect(report['buildOverBudget'], 1);
      expect(report['rasterOverBudget'], 1);
      expect(report['buildMs'], {'p50': 2.0, 'p95': 20.0, 'max': 20.0});
    },
  );

  test('partial batches remain incomplete until observed frames arrive', () {
    final window = FrameWindow()
      ..observe(110000)
      ..observe(140000)
      ..observe(170000)
      ..end = 170000;
    window.add([frame(110000), frame(140000)]);
    final partial = window.summary(refreshRate: 60);
    expect(partial['status'], 'partial-frame-evidence');
    expect(partial['observedFrameCount'], 3);
    expect(partial['matchedObservedFrameCount'], 2);
    expect(partial['timingCoverage'], 'partial-or-missing');
    window.add([frame(140000), frame(170000)]);
    final complete = window.summary(refreshRate: 60);
    expect(complete['status'], 'timings-recorded');
    expect(complete['sampleCount'], 3);
    expect(complete['matchedObservedFrameCount'], 3);
    expect(complete['vsyncGapMs'], {'p50': 30.0, 'p95': 30.0, 'max': 30.0});
  });

  test('window coverage matches begin-frame time despite vsync overhead', () {
    final window = FrameWindow()
      ..observe(100000)
      ..observe(116667)
      ..end = 116667;
    window.add([
      frame(90000, vsyncOverhead: 1000),
      frame(100000, vsyncOverhead: 1000),
      frame(116667, vsyncOverhead: 5000),
      frame(170000, vsyncOverhead: 1000),
    ]);
    final report = window.summary(refreshRate: 60);
    expect(report['status'], 'timings-recorded');
    expect(report['sampleCount'], 2);
    expect(report['matchedObservedFrameCount'], 2);
    expect(report['windowFramePhase'], 'buildStart');
    expect(report['vsyncGapMs'], {'p50': 12.667, 'p95': 12.667, 'max': 12.667});
  });

  test(
    'missing frame or refresh-rate evidence never becomes a smoothness pass',
    () {
      final window = FrameWindow()
        ..start = 100
        ..end = 200;
      window.add([frame(300)]);
      final missing = window.summary(refreshRate: 0);
      expect(missing['status'], 'missing-frame-evidence');
      expect(missing.containsKey('buildMs'), isFalse);
      expect(missing['frameBudgetMs'], isNull);
      window.add([frame(150)]);
      final unknownRate = window.summary(refreshRate: 0);
      expect(unknownRate['sampleCount'], 1);
      expect(unknownRate['buildOverBudget'], isNull);
      expect(unknownRate['rasterOverBudget'], isNull);
    },
  );

  test('timing batches stay bounded', () {
    final window = FrameWindow()
      ..start = 0
      ..end = 1000;
    window.add(List.generate(500, (index) => frame(index)));
    for (var index = 0; index < 500; index++) {
      window.observe(index);
    }
    final report = window.summary(refreshRate: 60);
    expect(report['observedFrameCount'], 500);
    expect(report['bufferedObservedFrames'], FrameWindow.capacity);
    expect(report['status'], 'partial-frame-evidence');
    expect(
      window.summary(refreshRate: 60)['bufferedFrames'],
      FrameWindow.capacity,
    );
    expect(
      window.summary(refreshRate: 60)['sampleCount'],
      FrameWindow.capacity,
    );
  });
}
