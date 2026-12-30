import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../design/widgets/vault_text_link.dart';
import '../../design/widgets/vault_circular_button.dart';

import '../../design/motion/vault_motion.dart' show VaultIosEdgeBack;
import '../../design/widgets/vault_window_layout.dart';
import '../qr_frame.dart';
import '../../design/theme/app_theme.dart';
import '../../design/theme/theme.dart';
import '../../copy/screen_copy.dart';
import '../../design/theme/design_tokens.dart';
import '../../design/widgets/task_components.dart';
import '../../design/widgets/pressable.dart';
import '../../design/accessibility/vault_identified_semantics.dart';
import '../../design/accessibility/vault_semantic_ids.dart';
import '../../design/widgets/vault_icon.dart';
import '../../design/widgets/vault_icon_paths.g.dart' show vaultIconPath;
import '../../design/theme/tokens.dart';
import '../../l10n/vault_l10n.dart';

part 'expandable_qr_plate.dart';
part 'qr_help_playback.dart';
part 'qr_playback_controls.dart';
part 'response_qr_presentation.dart';
part 'qr_matrix_painter.dart';
part 'qr_presentation_layout.dart';

class QrFramePlayer extends StatefulWidget {
  const QrFramePlayer({
    super.key,
    required this.frames,
    required this.isClosed,
    required this.label,
    this.maxSide = 360,
    this.preparing = false,
    this.showControls,
    this.compactControls = false,
    this.integratedPlayback = false,
    this.onCoarserDensity,
    this.quietZoneInPlate = false,
    this.platePadding = VaultQrPlate.quietZonePadding,
    this.semanticsIdentifierForPosition,
    this.frameFade = kAlwaysCompleteAnimation,
    this.accountPlayback = false,
    this.scanHelpOpen = false,
  });
  final List<QrFrame> frames;
  final bool Function() isClosed;
  final String label;
  final double maxSide;
  final double platePadding;
  final bool preparing;
  final Animation<double> frameFade;
  double get frameOpacity => frameFade.value;
  final bool accountPlayback, scanHelpOpen;

  /// Counts the white plate padding toward the matrix quiet zone.
  final bool quietZoneInPlate;
  final String Function(int position)? semanticsIdentifierForPosition;

  /// Overrides the default multipart-only control policy for a caller whose
  /// authoritative frame count is owned outside this widget.
  final bool? showControls;
  final bool compactControls;
  final bool integratedPlayback;
  final VoidCallback? onCoarserDensity;
  @override
  State<QrFramePlayer> createState() => _QrFramePlayerState();
}

class _QrFramePlayerState extends State<QrFramePlayer> {
  int _index = 0;
  late int _frameCount;
  bool _playing = true;
  bool _tickerEnabled = true;
  Timer? _timer;

  QrExpandController _expand = QrExpandController();

  @override
  void initState() {
    super.initState();
    _frameCount = widget.frames.length;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _syncPlaybackTimer();
  }

  @override
  void didUpdateWidget(QrFramePlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.frames, widget.frames) ||
        _frameCount != widget.frames.length) {
      _expand = QrExpandController();
      _index = 0;
      _restartPlaybackTimer();
    } else if (oldWidget.preparing != widget.preparing) {
      _syncPlaybackTimer();
    }
  }

  void _restartPlaybackTimer() {
    _frameCount = widget.frames.length;
    _syncPlaybackTimer(reset: true);
  }

  void _syncPlaybackTimer({bool reset = false}) {
    if (reset) {
      _timer?.cancel();
      _timer = null;
    }
    // Keep the 500ms owner-closure check alive while a paused multipart matrix
    // is visible so external owner retirement clears the plate fail-closed.
    if (_frameCount <= 1 ||
        widget.preparing ||
        !_tickerEnabled ||
        widget.isClosed()) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (_timer != null) return;
    _timer = Timer.periodic(const Duration(milliseconds: 500), (timer) {
      if (!mounted) return;
      if (widget.isClosed()) {
        timer.cancel();
        _timer = null;
        setState(() {});
      } else if (_playing && !widget.preparing && _tickerEnabled) {
        setState(() => _index = (_index + 1) % _frameCount);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _togglePlaying() => setState(() => _playing = !_playing);

  void _showNext() => setState(() {
    _playing = false;
    _index = (_index + 1) % _frameCount;
  });

  void _showPrevious() => setState(() {
    _playing = false;
    _index = (_index - 1) % _frameCount;
  });

  @override
  Widget build(BuildContext context) {
    final count = widget.frames.length;
    final showPlayback = widget.showControls ?? count > 1;
    return LayoutBuilder(
      builder: (context, constraints) {
        final controlExtent = widget.accountPlayback
            ? QrHelpPlayback.extentFor(context, constraints.maxWidth)
            : 48.0;
        final side = math.min(
          math.min(widget.maxSide, constraints.maxWidth),
          widget.accountPlayback && constraints.hasBoundedHeight
              ? math.max(0.0, constraints.maxHeight - controlExtent)
              : double.infinity,
        );
        if (widget.isClosed() || (count == 0 && !widget.preparing)) {
          return Center(
            heightFactor: 1,
            child: VaultQrPlate(
              size: side,
              padding: widget.platePadding,
              child: const SizedBox.expand(),
            ),
          );
        }
        final identifier = widget.semanticsIdentifierForPosition?.call(
          _index + 1,
        );
        final plate = Center(
          heightFactor: 1,
          child: widget.preparing
              ? Semantics(
                  identifier: identifier,
                  container: true,
                  label: ScreenCopy.preparingQr,
                  excludeSemantics: true,
                  child: VaultQrPlate(size: side, padding: widget.platePadding),
                )
              : ExpandableQrPlate(
                  controller: _expand,
                  playing: _playing,
                  onTogglePlaying: _togglePlaying,
                  onNext: _showNext,
                  frame: widget.frames[_index],
                  label: widget.label,
                  identifier: identifier,
                  side: side,
                  padding: widget.platePadding,
                  quietZoneInPlate: widget.quietZoneInPlate,
                  fade: widget.frameFade,
                  index: _index,
                  count: count,
                ),
        );
        if (widget.accountPlayback) {
          return QrHelpPlayback(
            plate: plate,
            index: _index,
            count: count,
            playing: _playing,
            helpOpen: widget.scanHelpOpen,
            onExpand: !widget.preparing ? _expand.open : null,
            onHelp: widget.preparing ? null : widget.onCoarserDensity,
            onPrevious: widget.preparing ? null : _showPrevious,
            onTogglePlaying: widget.preparing ? null : _togglePlaying,
            onNext: widget.preparing ? null : _showNext,
          );
        }
        if (showPlayback && widget.integratedPlayback) {
          return Center(
            child: ResponseQrPresentation(
              plate: plate,
              side: side,
              index: _index,
              count: count,
              playing: _playing,
              onTogglePlaying: widget.preparing ? null : _togglePlaying,
              onNext: widget.preparing ? null : _showNext,
              playbackLayoutCount: count,
              minimumControlTarget: VaultSizing.iconTarget,
            ),
          );
        }
        return QrPresentationLayout(
          maxSide: widget.compactControls ? constraints.maxWidth : side,
          plate: plate,
          controls: showPlayback || widget.compactControls
              ? QrPlaybackControls(
                  part: showPlayback
                      ? ScreenCopy.qrPart(_index + 1, count)
                      : null,
                  playing: _playing,
                  onTogglePlaying: widget.preparing ? null : _togglePlaying,
                  onNext: widget.preparing ? null : _showNext,
                  compact: widget.compactControls,
                  onCoarserDensity: widget.onCoarserDensity,
                )
              : null,
        );
      },
    );
  }
}
