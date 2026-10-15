// Separate diagnostic entry point: never imported by lib/main.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../ui/app_theme.dart';
import '../ui/design_tokens.dart';
import '../ui/haze_components.dart';
import '../ui/vault_entry_transition.dart';
import 'frame_window.dart';

void main() {
  if (kIsWeb || kReleaseMode) {
    throw StateError('Use a native debug/profile diagnostic target.');
  }
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(Brightness.light),
      darkTheme: buildAppTheme(Brightness.dark),
      home: const MotionProbe(),
    ),
  );
}

/// Measures the actual production transition around an inert public fixture.
/// No vault/controller/native service, wallet data or persistence is involved.
class MotionProbe extends StatefulWidget {
  const MotionProbe({super.key});

  @override
  State<MotionProbe> createState() => _MotionProbeState();
}

class _MotionProbeState extends State<MotionProbe> with WidgetsBindingObserver {
  final _transition = GlobalKey();
  FrameWindow _window = FrameWindow();
  Timer? _drain;
  Timer? _watchdog;
  Timer? _scheduledStart;
  final _runClock = Stopwatch();
  int _serial = 0;
  int _generation = 0;
  bool _busy = false;
  bool _sawReveal = false;
  bool _reduce = false;
  Map<String, Object?>? _report;
  Map<String, Object?>? _schedule;
  Map<String, Object?>? _activeSchedule;
  Map<String, Object?>? _interruption;
  bool? _revealOnResume;
  String? _publicationAfterResume;
  int? _actualStartEpochMs;

  bool get _controlsBusy => _busy || _scheduledStart != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SchedulerBinding.instance.addTimingsCallback(_timings);
  }

  void _timings(List<ui.FrameTiming> frames) {
    if (_busy) _window.add(frames);
  }

  bool _hasReveal(Element root) {
    if (root.widget.key == const ValueKey('vault-entry-reveal')) return true;
    var found = false;
    root.visitChildElements((child) {
      if (!found) found = _hasReveal(child);
    });
    return found;
  }

  void _scheduleInterruption() {
    if (_controlsBusy) return;
    const delay = Duration(seconds: 4);
    final generation = ++_generation;
    setState(() {
      _report = null;
      _schedule = {
        'schema': 'haze.motion-schedule.v1',
        'state': 'pending',
        'runSerial': _serial + 1,
        'scheduledStartEpochMs':
            DateTime.now().millisecondsSinceEpoch + delay.inMilliseconds,
        'delayMs': delay.inMilliseconds,
      };
    });
    _scheduledStart = Timer(delay, () {
      _scheduledStart = null;
      if (!mounted ||
          generation != _generation ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      _run(fromSchedule: true);
    });
  }

  void _run({bool fromSchedule = false}) {
    if (_controlsBusy) return;
    setState(() {
      _busy = true;
      _sawReveal = false;
      _window = FrameWindow();
      _report = null;
      _serial++;
      _generation++;
      _activeSchedule = fromSchedule ? _schedule : null;
      _schedule = null;
      _interruption = null;
      _revealOnResume = null;
      _publicationAfterResume = null;
      _actualStartEpochMs = DateTime.now().millisecondsSinceEpoch;
    });
    _runClock
      ..reset()
      ..start();
    final generation = _generation;
    SchedulerBinding.instance.addPostFrameCallback((_) => _observe(generation));
    _watchdog = Timer(const Duration(seconds: 5), () {
      if (mounted &&
          generation == _generation &&
          _window.endTimestamp == null) {
        _closeWindow('observation-timeout');
      }
    });
  }

  void _observe(int generation) {
    if (!mounted || generation != _generation || _window.endTimestamp != null) {
      return;
    }
    final raw =
        SchedulerBinding.instance.currentSystemFrameTimeStamp.inMicroseconds;
    _window.observe(
      frameNumber: ui.PlatformDispatcher.instance.frameData.frameNumber,
      rawFrameTimestamp: raw,
    );
    final root = _transition.currentContext;
    final present = root is Element && _hasReveal(root);
    _sawReveal |= present;
    if (!present) {
      _closeWindow(_sawReveal ? 'reveal-hidden' : 'no-reveal');
      return;
    }
    SchedulerBinding.instance.addPostFrameCallback((_) => _observe(generation));
  }

  void _closeWindow(String outcome) {
    if (_window.endTimestamp != null) return;
    _window.endTimestamp =
        SchedulerBinding.instance.currentSystemFrameTimeStamp.inMicroseconds;
    _watchdog?.cancel();
    final generation = _generation;
    // Allow batched engine timings to arrive; coverage remains explicit.
    _drain = Timer(const Duration(milliseconds: 1500), () {
      if (!mounted || generation != _generation) return;
      if (_interruption != null &&
          (_revealOnResume == null ||
              WidgetsBinding.instance.lifecycleState !=
                  AppLifecycleState.resumed)) {
        _publicationAfterResume = outcome;
        return;
      }
      _publish(outcome);
    });
  }

  void _publish(String outcome) {
    _runClock.stop();
    final media = MediaQuery.of(context);
    final accessibility =
        WidgetsBinding.instance.platformDispatcher.accessibilityFeatures;
    final result = <String, Object?>{
      'schema': 'haze.motion-diagnostic.v1',
      'syntheticOnly': true,
      'realPersistedSetupExecuted': false,
      'sourceRevision': const String.fromEnvironment(
        'SEAL_CAPTURE_SOURCE_REVISION',
        defaultValue: 'unspecified',
      ),
      'sourceRevisionProvided':
          const String.fromEnvironment(
            'SEAL_CAPTURE_SOURCE_REVISION',
            defaultValue: 'unspecified',
          ) !=
          'unspecified',
      'runSerial': _serial,
      'platform': defaultTargetPlatform.name,
      'rendererMode': kProfileMode ? 'profile' : 'debug',
      'brightness': Theme.of(context).brightness.name,
      'logicalWidth': media.size.width,
      'logicalHeight': media.size.height,
      'devicePixelRatio': media.devicePixelRatio,
      'textScaleAt16': media.textScaler.scale(16) / 16,
      'reducedMotion': _reduce || HazeMotion.reduced(context),
      'diagnosticReduceMotionOverride': _reduce,
      'mediaDisableAnimations': media.disableAnimations,
      'mediaAccessibleNavigation': media.accessibleNavigation,
      'engineDisableAnimations': accessibility.disableAnimations,
      'engineReduceMotion': accessibility.reduceMotion,
      'engineAccessibleNavigation': accessibility.accessibleNavigation,
      'targetDurationMs': HazeMotion.paperReveal.inMilliseconds,
      'outcome': outcome,
      'revealObserved': _sawReveal,
      'naturalCompletionVerified': false,
      'schedule': _activeSchedule,
      'interruption': _interruption == null
          ? null
          : {
              ..._interruption!,
              'revealPresentOnFirstResumeFrame': _revealOnResume,
              'lifecycleAtPublication':
                  WidgetsBinding.instance.lifecycleState?.name,
            },
      'observer': 'post-frame element traversal; observer overhead is present',
      ..._window.summary(refreshRate: View.of(context).display.refreshRate),
    };
    // Numeric public-fixture diagnostics only, in this separate entry point.
    debugPrint('HAZE_MOTION_METRICS ${jsonEncode(result)}');
    setState(() {
      _busy = false;
      _report = result;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_scheduledStart != null && state != AppLifecycleState.resumed) {
      _scheduledStart!.cancel();
      _scheduledStart = null;
      _generation++;
      setState(
        () => _schedule = {...?_schedule, 'state': 'cancelled-before-start'},
      );
    }
    if (_busy && state != AppLifecycleState.resumed) {
      final root = _transition.currentContext;
      _interruption ??= {
        'runSerial': _serial,
        'state': state.name,
        'revealPresentAtLifecycle': root is Element && _hasReveal(root),
        'revealObservedBeforeLifecycle': _sawReveal,
        'observedFrameCount': _window.summary(
          refreshRate: View.of(context).display.refreshRate,
        )['observedFrameCount'],
        'actualStartEpochMs': _actualStartEpochMs,
        'eventEpochMs': DateTime.now().millisecondsSinceEpoch,
        'elapsedSinceStartUs': _runClock.elapsedMicroseconds,
      };
      _closeWindow('interrupted');
    } else if (_busy &&
        state == AppLifecycleState.resumed &&
        _interruption != null &&
        (_revealOnResume == null || _publicationAfterResume != null)) {
      final generation = _generation;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            generation != _generation ||
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed) {
          return;
        }
        final root = _transition.currentContext;
        _revealOnResume ??= root is Element && _hasReveal(root);
        if (_publicationAfterResume case final outcome?) {
          _publicationAfterResume = null;
          _publish(outcome);
        }
      });
      SchedulerBinding.instance.scheduleFrame();
    }
  }

  @override
  void dispose() {
    _generation++;
    _drain?.cancel();
    _watchdog?.cancel();
    _scheduledStart?.cancel();
    _runClock.stop();
    SchedulerBinding.instance.removeTimingsCallback(_timings);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      disableAnimations: _reduce || MediaQuery.of(context).disableAnimations,
    ),
    child: VaultEntryTransition(
      key: _transition,
      completionSerial: _serial,
      child: Scaffold(
        body: SafeArea(
          child: HazePage(
            child: ListView(
              children: [
                const Row(
                  children: [
                    HazeRoninMark(size: 28),
                    SizedBox(width: 12),
                    Text(
                      'Vizor Vault',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                const Text('Public rendering fixture · no wallet'),
                const Divider(height: 32),
                HazeSurface(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Icon(Icons.qr_code_scanner, size: 48),
                      const SizedBox(height: 24),
                      Text(
                        'Sign a payment',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'This scene contains no keys, requests or native services.',
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                const HazeSurface(
                  child: Text('Account QR\nReceive address check'),
                ),
                const SizedBox(height: 24),
                CheckboxListTile(
                  value: _reduce,
                  onChanged: _controlsBusy
                      ? null
                      : (value) => setState(() => _reduce = value!),
                  title: const Text('Reduce motion for diagnostic'),
                ),
                FilledButton(
                  onPressed: _controlsBusy ? null : _run,
                  child: Text(
                    _busy ? 'Collecting frame timings…' : 'Run paper reveal',
                  ),
                ),
                const SizedBox(height: 12),
                Semantics(
                  identifier: 'motion-schedule',
                  value: _schedule == null ? 'idle' : jsonEncode(_schedule),
                  child: OutlinedButton(
                    onPressed: _controlsBusy ? null : _scheduleInterruption,
                    child: const Text('Schedule interruption run'),
                  ),
                ),
                if (_report case final report?) ...[
                  const SizedBox(height: 16),
                  Semantics(
                    identifier: 'motion-metrics',
                    label: 'Motion metrics',
                    value: jsonEncode(report),
                    child: ExcludeSemantics(
                      child: Text(
                        const JsonEncoder.withIndent('  ').convert(report),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
