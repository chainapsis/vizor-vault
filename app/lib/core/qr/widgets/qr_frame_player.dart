import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../design/widgets/vault_text_link.dart';
import '../../design/widgets/vault_circular_button.dart';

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
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _restartPlaybackTimer();
  }

  @override
  void didUpdateWidget(QrFramePlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.frames, widget.frames) ||
        _frameCount != widget.frames.length) {
      _index = 0;
      _restartPlaybackTimer();
    }
  }

  void _restartPlaybackTimer() {
    _timer?.cancel();
    _timer = null;
    _frameCount = widget.frames.length;
    if (_frameCount <= 1 || widget.isClosed()) return;
    _timer = Timer.periodic(const Duration(milliseconds: 500), (timer) {
      if (!mounted) return;
      if (widget.isClosed()) {
        timer.cancel();
        _timer = null;
        setState(() {});
      } else if (_playing && !widget.preparing) {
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
        final plate = Center(
          heightFactor: 1,
          child: Semantics(
            identifier: widget.semanticsIdentifierForPosition?.call(_index + 1),
            container: true,
            label: widget.preparing
                ? ScreenCopy.preparingQr
                : ScreenCopy.qrFrameSemantics(widget.label, _index + 1, count),
            image: !widget.preparing,
            child: ExcludeSemantics(
              child: VaultQrPlate(
                size: side,
                padding: widget.platePadding,
                child: widget.preparing
                    ? null
                    : FadeTransition(
                        opacity: widget.frameFade,
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: QrMatrixPainter(
                              widget.frames[_index],
                              quietZoneOutside: widget.quietZoneInPlate
                                  ? widget.platePadding
                                  : 0,
                              background: context.qrPlate,
                            ),
                          ),
                        ),
                      ),
              ),
            ),
          ),
        );
        if (widget.accountPlayback) {
          return QrHelpPlayback(
            plate: plate,
            index: _index,
            count: count,
            playing: _playing,
            helpOpen: widget.scanHelpOpen,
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
