import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../qr_frame.dart';
import '../response_limits.dart';
import '../qr_frame_source.dart';
import '../../native/native_client.dart';
import '../../copy/screen_copy.dart';
import '../../design/theme/app_theme.dart';
import '../../design/theme/design_tokens.dart';
import 'qr_frame_player.dart';
import '../../design/widgets/task_components.dart';

/// Displays one owner-backed QR frame at a time without caching the sequence.
class LazyQrFramePlayer extends StatefulWidget {
  const LazyQrFramePlayer({
    super.key,
    required this.source,
    required this.label,
    required this.onUnavailable,
    this.maxSide = 360,
    this.platePadding = VaultQrPlate.quietZonePadding,
    this.plateKey,
    this.preparing = false,
    this.maximumFrameCount = 12,
    this.frameInterval = const Duration(milliseconds: 500),
    this.semanticsIdentifierForPosition,
    this.helpOpen = false,
    this.onHelp,
    this.layoutBuilder,
  });

  final QrFrameSource source;
  final String label;
  final void Function(NativeFailure failure) onUnavailable;
  final double maxSide;
  final double platePadding;
  final Key? plateKey;
  final bool preparing;
  final String Function(int position)? semanticsIdentifierForPosition;
  final bool helpOpen;
  final VoidCallback? onHelp;

  /// Keep one player and frame source as the plate and controls move between panes.
  final Widget Function(Widget plate, Widget controls)? layoutBuilder;

  /// Admission limit from the already validated response profile.
  final int maximumFrameCount;

  /// Full visible dwell after each successful serial frame load.
  final Duration frameInterval;

  @override
  State<LazyQrFramePlayer> createState() => _LazyQrFramePlayerState();
}

class _LoadRequest {
  const _LoadRequest({
    required this.source,
    required this.sourceSerial,
    required this.generation,
    required this.position,
    required this.automatic,
  });

  final QrFrameSource source;
  final int sourceSerial;
  final int generation;
  final int position;
  final bool automatic;
}

class _LazyQrFramePlayerState extends State<LazyQrFramePlayer>
    with WidgetsBindingObserver {
  static const _minimumFrameCount = 1;
  static const _maximumFrameCount = ResponseLimits.maximumPlaybackFrames;

  /// A response's repair frames stay within the UR sequence numbers.
  static const _maximumRepairFrameCount = ResponseLimits.maximumSequenceNumber;

  QrFrame? _frame;
  Timer? _timer;
  Timer? _preparingLabelDelay;
  _LoadRequest? _queuedLoad;
  bool _loadInFlight = false;
  bool _pendingAutomatic = false;
  bool _playing = true;
  bool _foreground = false;
  bool _attached = true;
  bool _eligible = false;
  bool _failed = false;
  bool _unavailableReported = false;
  bool _disposed = false;
  int _frameCount = 0;
  int _repairFrameCount = 0;

  /// The visible frame's playback position. Past [_frameCount], only automatic
  /// playback shows repair frames, before it starts again.
  int _position = 0;
  int _sourceSerial = 0;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _configureSource();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _refreshEligibility(rebuild: false);
  }

  @override
  void didUpdateWidget(LazyQrFramePlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final replacedSource = !identical(oldWidget.source, widget.source);
    if (replacedSource ||
        oldWidget.maximumFrameCount != widget.maximumFrameCount ||
        oldWidget.frameInterval != widget.frameInterval) {
      _invalidate(closeFrame: true);
      _eligible = false;
      _sourceSerial++;
      _position = 0;
      _playing = true;
      _failed = false;
      _unavailableReported = false;
      _configureSource();
      if (replacedSource && !_failed && !widget.preparing) {
        // The old matrix is already gone. Wait briefly before adding copy
        // and a screen-reader label while the replacement frame loads.
        _preparingLabelDelay = Timer(VaultMotion.loadingDelay, () {
          setState(() => _preparingLabelDelay = null);
        });
      }
    }
    _refreshEligibility(rebuild: false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _refreshEligibility(rebuild: true);
  }

  @override
  void deactivate() {
    _attached = false;
    _applyEligibility(false, rebuild: false);
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _attached = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refreshEligibility(rebuild: true);
    });
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _invalidate(closeFrame: true);
    super.dispose();
  }

  void _configureSource() {
    try {
      _frameCount = widget.source.frameCount;
      _repairFrameCount = widget.source.repairFrameCount;
    } catch (_) {
      _frameCount = 0;
      _repairFrameCount = 0;
    }
    if (widget.frameInterval <= Duration.zero ||
        widget.maximumFrameCount < _minimumFrameCount ||
        widget.maximumFrameCount > _maximumFrameCount ||
        _frameCount < _minimumFrameCount ||
        _frameCount > widget.maximumFrameCount ||
        _repairFrameCount < 0 ||
        _repairFrameCount > _maximumRepairFrameCount ||
        _sourceClosed()) {
      _failed = true;
      _reportUnavailable(const NativeFailure('invalid_shared_spend_frame'));
    }
  }

  bool _sourceClosed() {
    try {
      return widget.source.isClosed;
    } catch (_) {
      return true;
    }
  }

  bool _isCurrentRoute() => ModalRoute.isCurrentOf(context) ?? true;

  void _refreshEligibility({required bool rebuild}) {
    if (_disposed) return;
    if (_sourceClosed()) {
      _fail(rebuild: rebuild, failure: const NativeFailure('response_closed'));
      return;
    }
    final eligible =
        _attached &&
        _foreground &&
        !widget.preparing &&
        _isCurrentRoute() &&
        TickerMode.valuesOf(context).enabled;
    _applyEligibility(eligible, rebuild: rebuild);
  }

  void _applyEligibility(bool eligible, {required bool rebuild}) {
    if (_eligible == eligible) return;
    _eligible = eligible;
    if (!eligible) {
      _invalidate(closeFrame: true);
      if (rebuild && mounted) setState(() {});
      return;
    }
    if (!_failed) {
      _generation++;
      _queueOrStart(
        _LoadRequest(
          source: widget.source,
          sourceSerial: _sourceSerial,
          generation: _generation,
          position: _position,
          automatic: false,
        ),
      );
    }
    if (rebuild && mounted) setState(() {});
  }

  void _invalidate({required bool closeFrame}) {
    _generation++;
    _timer?.cancel();
    _timer = null;
    _clearPreparingLabelDelay();
    _queuedLoad = null;
    if (closeFrame) {
      _frame?.close();
      _frame = null;
    }
  }

  void _clearPreparingLabelDelay() {
    _preparingLabelDelay?.cancel();
    _preparingLabelDelay = null;
  }

  void _fail({required bool rebuild, required NativeFailure failure}) {
    if (_failed) return;
    _failed = true;
    _eligible = false;
    _invalidate(closeFrame: true);
    if (rebuild && mounted) setState(() {});
    _reportUnavailable(failure);
  }

  void _reportUnavailable(NativeFailure failure) {
    if (_unavailableReported || _disposed) return;
    _unavailableReported = true;
    final sourceSerial = _sourceSerial;
    final callback = widget.onUnavailable;
    scheduleMicrotask(() {
      if (!_disposed && mounted && _failed && sourceSerial == _sourceSerial) {
        callback(failure);
      }
    });
  }

  void _queueOrStart(_LoadRequest request) {
    if (_disposed || _failed || !_eligible) return;
    if (_loadInFlight) {
      _queuedLoad = request;
      return;
    }
    _startLoad(request);
  }

  void _startLoad(_LoadRequest request) {
    _loadInFlight = true;
    _pendingAutomatic = request.automatic;
    _timer?.cancel();
    _timer = null;
    unawaited(_load(request));
  }

  Future<void> _load(_LoadRequest request) async {
    QrFrame? loaded;
    NativeFailure? failure;
    try {
      loaded = await request.source.load(request.position);
    } catch (error) {
      failure = error is NativeFailure
          ? error
          : const NativeFailure('response_frame_unavailable');
    }

    final current =
        !_disposed &&
        mounted &&
        _eligible &&
        !_failed &&
        identical(request.source, widget.source) &&
        request.sourceSerial == _sourceSerial &&
        request.generation == _generation &&
        (!request.automatic || _playing);
    var closed = false;
    try {
      closed = request.source.isClosed;
    } catch (_) {
      closed = true;
    }

    if (loaded != null) {
      if (!current || closed || failure != null) {
        loaded.close();
      } else {
        final previous = _frame;
        _frame = loaded;
        _position = request.position;
        _clearPreparingLabelDelay();
        previous?.close();
        setState(() {});
        _scheduleTick();
      }
    }

    if (current && (failure != null || closed)) {
      _fail(
        rebuild: true,
        failure: failure ?? const NativeFailure('response_frame_unavailable'),
      );
    }

    _loadInFlight = false;
    _pendingAutomatic = false;
    final queued = _queuedLoad;
    _queuedLoad = null;
    if (queued != null &&
        !_disposed &&
        !_failed &&
        _eligible &&
        identical(queued.source, widget.source) &&
        queued.sourceSerial == _sourceSerial &&
        queued.generation == _generation) {
      _startLoad(queued);
    }
  }

  void _scheduleTick() {
    _timer?.cancel();
    if (_disposed || !_eligible || _failed || _frame == null) return;
    _timer = Timer(widget.frameInterval, () {
      _timer = null;
      if (_disposed || !_eligible || _failed) return;
      if (_sourceClosed()) {
        _fail(rebuild: true, failure: const NativeFailure('response_closed'));
        return;
      }
      if (_playing && _frameCount > 1) {
        _queueOrStart(
          _LoadRequest(
            source: widget.source,
            sourceSerial: _sourceSerial,
            generation: _generation,
            position: (_position + 1) % (_frameCount + _repairFrameCount),
            automatic: true,
          ),
        );
      } else {
        _scheduleTick();
      }
    });
  }

  void _togglePlaying() {
    if (_playing) {
      _playing = false;
      _timer?.cancel();
      _timer = null;
      if (_loadInFlight && _pendingAutomatic) {
        _generation++;
        _queuedLoad = null;
      }
      // Paused, the code is the part that its label names.
      if (_position >= _frameCount) {
        _queueOrStart(
          _LoadRequest(
            source: widget.source,
            sourceSerial: _sourceSerial,
            generation: _generation,
            position: _labelIndex,
            automatic: false,
          ),
        );
      }
    } else {
      _playing = true;
    }
    setState(() {});
    _scheduleTick();
  }

  /// The part that the visible frame's label names. Repair frames continue
  /// its count.
  int get _labelIndex => _frameCount == 0 ? 0 : _position % _frameCount;

  void _showPrevious() => _showFrame(-1);
  void _showNext() => _showFrame(1);

  void _showFrame(int step) {
    _playing = false;
    _timer?.cancel();
    _timer = null;
    if (_loadInFlight && !_pendingAutomatic) {
      setState(() {});
      return;
    }
    if (_loadInFlight && _pendingAutomatic) {
      _generation++;
    }
    final request = _LoadRequest(
      source: widget.source,
      sourceSerial: _sourceSerial,
      generation: _generation,
      position: (_labelIndex + step + _frameCount) % _frameCount,
      automatic: false,
    );
    _queueOrStart(request);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (!_failed && _sourceClosed()) {
      _fail(rebuild: false, failure: const NativeFailure('response_closed'));
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final controlsExtent = QrHelpPlayback.extentFor(
          context,
          constraints.maxWidth,
        );
        final side = math.min(
          math.min(widget.maxSide, constraints.maxWidth),
          constraints.hasBoundedHeight
              ? math.max(0.0, constraints.maxHeight - controlsExtent)
              : double.infinity,
        );
        final frame = _frame;
        final visible =
            _eligible && !_failed && !_sourceClosed() && frame != null;
        if (!visible && !widget.preparing && (!_eligible || _failed)) {
          final hidden = SizedBox(
            key: const ValueKey('lazy-qr-frame-hidden'),
            width: side,
            height: side + controlsExtent,
          );
          return widget.layoutBuilder?.call(hidden, const SizedBox.shrink()) ??
              hidden;
        }
        final showPreparing = _preparingLabelDelay == null;
        final plate = Semantics(
          identifier: visible || showPreparing
              ? widget.semanticsIdentifierForPosition?.call(_labelIndex + 1)
              : null,
          container: true,
          label: visible
              ? ScreenCopy.qrFrameSemantics(
                  widget.label,
                  _labelIndex + 1,
                  _frameCount,
                )
              : showPreparing
              ? ScreenCopy.preparingQr
              : null,
          image: visible,
          child: ExcludeSemantics(
            child: Center(
              heightFactor: 1,
              child: VaultQrPlate(
                key: widget.plateKey,
                size: widget.layoutBuilder == null ? side : double.infinity,
                padding: widget.platePadding,
                child: visible
                    ? CustomPaint(
                        painter: QrMatrixPainter(
                          frame,
                          quietZoneOutside: widget.platePadding,
                          background: context.qrPlate,
                        ),
                      )
                    : showPreparing
                    ? null
                    : const SizedBox.expand(),
              ),
            ),
          ),
        );
        final playback = QrHelpPlayback(
          key: const ValueKey('response-qr-card'),
          plate: widget.layoutBuilder == null ? plate : const SizedBox.shrink(),
          index: _labelIndex,
          count: _frameCount,
          playing: _playing,
          helpOpen: widget.helpOpen,
          onHelp: visible ? widget.onHelp : null,
          onPrevious: visible ? _showPrevious : null,
          onTogglePlaying: visible ? _togglePlaying : null,
          onNext: visible ? _showNext : null,
        );
        return widget.layoutBuilder?.call(plate, playback) ?? playback;
      },
    );
  }
}
