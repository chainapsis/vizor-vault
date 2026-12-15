import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../native/native_client.dart';
import '../../native/presentation_preferences_client.dart';

/// Shows private QR content only while its exact native presentation lease is
/// confirmed and this route is eligible to present it.
class QrPresentationSurface extends StatefulWidget {
  const QrPresentationSurface({
    super.key,
    required this.service,
    required this.id,
    required this.child,
    required this.onUnavailable,
    this.onAvailable,
    this.preparing,
    this.hiddenBuilder,
    this.boostBrightness = true,
  });

  final QrPresentationClient service;
  final bool boostBrightness;
  final String id;
  final Widget child;
  final void Function(NativeFailure failure) onUnavailable;
  final VoidCallback? onAvailable;
  final Widget? preparing;

  /// Non-QR navigation only. Never mount the player without a confirmed lease.
  final WidgetBuilder? hiddenBuilder;

  @override
  State<QrPresentationSurface> createState() => _QrPresentationSurfaceState();
}

class _QrPresentationSurfaceState extends State<QrPresentationSurface>
    with WidgetsBindingObserver {
  AppLifecycleState? _lifecycleState;
  _PresentationIntent? _desired;
  _PresentationIntent? _lease;
  _PresentationIntent? _visible;
  final Set<int> _failedIntents = {};
  final Set<int> _reportedIntents = {};
  final Set<int> _availableIntents = {};
  final Set<int> _pendingAvailableIntents = {};
  var _nextIntent = 0;
  var _attached = true;
  var _draining = false;
  var _needsDrain = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lifecycleState = WidgetsBinding.instance.lifecycleState;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _refreshDesired();
  }

  @override
  void didUpdateWidget(QrPresentationSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    _refreshDesired();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
    _refreshDesired(rebuild: true);
  }

  @override
  void deactivate() {
    _attached = false;
    _replaceDesired(null);
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _attached = true;
    _refreshDesired();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _attached = false;
    _replaceDesired(null);
    super.dispose();
  }

  bool get _eligible =>
      _attached &&
      _lifecycleState == AppLifecycleState.resumed &&
      (ModalRoute.isCurrentOf(context) ?? true) &&
      TickerMode.valuesOf(context).enabled;

  void _refreshDesired({bool rebuild = false}) {
    final current = _desired;
    if (_eligible &&
        current != null &&
        identical(current.service, widget.service) &&
        current.id == widget.id &&
        current.boostBrightness == widget.boostBrightness) {
      return;
    }
    final next = _eligible
        ? _PresentationIntent(
            service: widget.service,
            boostBrightness: widget.boostBrightness,
            id: widget.id,
            serial: ++_nextIntent,
            onAvailable: widget.onAvailable,
          )
        : null;
    final hidContent = _visible != null;
    _replaceDesired(next);
    if (rebuild && hidContent && mounted) setState(() {});
  }

  void _replaceDesired(_PresentationIntent? next) {
    if (identical(_desired, next)) return;
    _desired = next;
    _visible = null;
    _scheduleDrain();
  }

  void _scheduleDrain() {
    _needsDrain = true;
    if (_draining) return;
    scheduleMicrotask(_drain);
  }

  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    try {
      while (_needsDrain) {
        _needsDrain = false;
        await _reconcileOnce();
      }
    } finally {
      _draining = false;
      if (_needsDrain) scheduleMicrotask(_drain);
    }
  }

  Future<void> _reconcileOnce() async {
    final lease = _lease;
    final desired = _desired;
    if (lease != null && !identical(lease, desired)) {
      try {
        await lease.service.end(lease.id);
      } catch (error) {
        _reportUnavailable(
          desired?.serial ?? lease.serial,
          _boundedFailure(error),
        );
        return;
      }
      if (identical(_lease, lease)) _lease = null;
      _needsDrain = true;
      return;
    }

    if (lease != null) {
      if (identical(lease, desired) &&
          !_failedIntents.contains(lease.serial) &&
          mounted &&
          _eligible &&
          !identical(_visible, lease)) {
        setState(() => _visible = lease);
      }
      return;
    }

    if (desired == null || _failedIntents.contains(desired.serial)) return;

    try {
      await desired.service.begin(
        desired.id,
        boostBrightness: desired.boostBrightness,
      );
    } catch (error) {
      final stillDesired = identical(_desired, desired);
      _failedIntents.add(desired.serial);
      if (stillDesired) {
        _reportUnavailable(desired.serial, _boundedFailure(error));
      }

      // A rejected or interrupted bridge call can have an unknown delivery
      // outcome. Exact-id cleanup is safe and prevents a possible native lease
      // from surviving a failed Dart acquisition.
      _lease = desired;
      try {
        await desired.service.end(desired.id);
      } catch (error) {
        _reportUnavailable(
          _desired?.serial ?? desired.serial,
          _boundedFailure(error),
        );
        return;
      }
      if (identical(_lease, desired)) _lease = null;
      if (!identical(_desired, desired)) _needsDrain = true;
      return;
    }

    _lease = desired;
    if (mounted) _refreshDesired();
    if (identical(_desired, desired) &&
        mounted &&
        _eligible &&
        !_failedIntents.contains(desired.serial)) {
      setState(() => _visible = desired);
      _reportAvailableAfterPaint(desired);
    } else {
      _needsDrain = true;
    }
  }

  void _reportAvailableAfterPaint(_PresentationIntent intent) {
    if (!_pendingAvailableIntents.add(intent.serial)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingAvailableIntents.remove(intent.serial);
      if (!mounted ||
          !_eligible ||
          !identical(_desired, intent) ||
          !identical(_visible, intent) ||
          _failedIntents.contains(intent.serial)) {
        return;
      }
      if (_availableIntents.add(intent.serial)) intent.onAvailable?.call();
    });
  }

  NativeFailure _boundedFailure(Object error) => error is NativeFailure
      ? error
      : const NativeFailure('qr_presentation_unconfirmed');

  void _reportUnavailable(int serial, NativeFailure failure) {
    _failedIntents.add(serial);
    final hidContent = _visible?.serial == serial;
    if (hidContent) _visible = null;
    if (hidContent && mounted) setState(() {});
    if (_reportedIntents.add(serial) && mounted) {
      widget.onUnavailable(failure);
    }
  }

  @override
  Widget build(BuildContext context) {
    final desired = _desired;
    if (desired != null && identical(_visible, desired)) {
      return widget.child;
    }
    if (desired != null && !_failedIntents.contains(desired.serial)) {
      return widget.preparing ??
          const Center(
            child: Text(
              'Preparing QR…',
              key: ValueKey('qr-presentation-loading'),
            ),
          );
    }
    return widget.hiddenBuilder?.call(context) ??
        const SizedBox.shrink(key: ValueKey('qr-presentation-hidden'));
  }
}

final class _PresentationIntent {
  const _PresentationIntent({
    required this.service,
    required this.id,
    required this.serial,
    required this.boostBrightness,
    required this.onAvailable,
  });

  final QrPresentationClient service;
  final bool boostBrightness;
  final String id;
  final int serial;
  final VoidCallback? onAvailable;
}
