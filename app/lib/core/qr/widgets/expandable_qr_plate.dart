part of 'qr_frame_player.dart';

/// Lets the help row expand the live matrix without retaining frame data.
class QrExpandController {
  final _key = GlobalKey<_ExpandableQrPlateState>();
  void open() => _key.currentState?._open();
}

/// The portal belongs to the visible plate. Pushing a route would revoke the
/// presentation lease and restart lazy playback. Only one matrix is painted.
class ExpandableQrPlate extends StatefulWidget {
  ExpandableQrPlate({
    required QrExpandController controller,
    required this.frame,
    required this.label,
    required this.identifier,
    required this.side,
    required this.padding,
    required this.index,
    required this.count,
    required this.playing,
    required this.onTogglePlaying,
    required this.onNext,
    this.plateKey,
    this.quietZoneInPlate = true,
    this.fade = kAlwaysCompleteAnimation,
  }) : super(key: controller._key);

  final QrFrame frame;
  final String label;
  final String? identifier;
  final double side, padding;
  final int index, count;
  final bool quietZoneInPlate, playing;
  final VoidCallback onTogglePlaying, onNext;
  final Key? plateKey;
  final Animation<double> fade;

  @override
  State<ExpandableQrPlate> createState() => _ExpandableQrPlateState();
}

class _ExpandableQrPlateState extends State<ExpandableQrPlate>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion;

  @override
  void initState() {
    super.initState();
    _motion =
        AnimationController(
          vsync: this,
          duration: VaultMotion.base,
          reverseDuration: VaultMotion.disclosure,
        )..addStatusListener((status) {
          if (status == AnimationStatus.dismissed) _hide();
        });
  }

  void _hide() {
    if (!_portal.isShowing) return;
    _portal.hide();
    setState(() {});
  }

  final _portal = OverlayPortalController();
  final _focus = FocusScopeNode(
    traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
  );
  LocalHistoryEntry? _entry;

  void _open() {
    final route = ModalRoute.of(context);
    if (_entry != null ||
        route == null ||
        !route.isCurrent ||
        !TickerMode.valuesOf(context).enabled ||
        widget.frame.isClosed ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    final entry = LocalHistoryEntry(
      impliesAppBarDismissal: false,
      onRemove: () {
        if (_entry == null) return;
        _entry = null;
        if (VaultMotion.reduced(context) || _motion.isDismissed) {
          _motion.stop();
          _hide();
        } else {
          _motion.reverse();
        }
      },
    );
    _entry = entry;
    route.addLocalHistoryEntry(entry);
    _portal.show();
    if (VaultMotion.reduced(context)) {
      _motion.value = 1;
    } else {
      _motion.forward(from: 0);
    }
    setState(() {});
  }

  void _close() => _entry?.remove();

  @override
  void dispose() {
    final entry = _entry;
    _entry = null;
    entry?.remove();
    _motion.dispose();
    _focus.dispose();
    super.dispose();
  }

  Widget _matrix(BuildContext context, {double? pixelRatio, double? padding}) =>
      RepaintBoundary(
        child: CustomPaint(
          painter: QrMatrixPainter(
            widget.frame,
            background: padding == null ? context.qrPlate : Colors.white,
            quietZoneOutside: pixelRatio == null && widget.quietZoneInPlate
                ? padding ?? widget.padding
                : 0,
            pixelRatio: pixelRatio,
          ),
        ),
      );

  Widget _action({required bool expanded, required Widget child}) {
    final action = expanded
        ? ScreenCopy.closeFullscreenQr
        : ScreenCopy.enlargeQr;
    final android = Theme.of(context).platform == TargetPlatform.android;
    return Semantics(
      identifier: widget.identifier,
      container: true,
      label: ScreenCopy.qrFrameSemantics(
        widget.label,
        widget.index + 1,
        widget.count,
      ),
      // Android appends ordinary hints to the frame description. Keep the
      // frame label stable and expose the action through TalkBack's tap hint.
      hint: android ? null : action,
      onTapHint: android ? action : null,
      enabled: true,
      image: true,
      button: true,
      onTap: expanded ? _close : _open,
      child: ExcludeSemantics(
        child: Pressable(
          scale: 1,
          onPressed: expanded ? _close : _open,
          child: child,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => OverlayPortal.overlayChildLayoutBuilder(
    controller: _portal,
    overlayChildBuilder: (context, info) => Positioned.fill(
      child: BlockSemantics(
        child: FocusScope(
          autofocus: true,
          node: _focus,
          child: VaultIosEdgeBack(
            enabled: true,
            onBack: _close,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: _close,
              // The inline task frame has consumed window insets and may
              // be narrower than the wallet's overlay.
              child: MediaQuery.fromView(
                view: View.of(context),
                child: Builder(
                  builder: (context) => _fullscreen(
                    context,
                    MatrixUtils.transformRect(
                      info.childPaintTransform,
                      Offset.zero & info.childSize,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
    child: _portal.isShowing
        ? SizedBox.square(dimension: widget.side)
        : _action(
            expanded: false,
            child: VaultQrPlate(
              key: widget.plateKey,
              size: widget.side,
              padding: widget.padding,
              child: FadeTransition(
                opacity: widget.fade,
                child: _matrix(context),
              ),
            ),
          ),
  );

  Widget _fullscreen(BuildContext context, Rect origin) {
    final area = VaultWindowLayout.of(
      context,
      primaryMinimum: const Size.square(1),
      maxWidth: double.infinity,
    ).primary;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final controls = widget.count > 1;
    final rail = area.width > area.height && area.height >= 172;
    final available = rail
        ? Rect.fromLTRB(
            area.left + 12,
            area.top + 12,
            area.right - 68,
            area.bottom - 12,
          )
        : Rect.fromLTRB(
            area.left + 12,
            area.top + 58,
            area.right - 12,
            area.bottom - (controls ? 58 : 12),
          );
    final side =
        (math.max(0.0, available.shortestSide) * ratio).floor() / ratio;
    final screenCenter = MediaQuery.sizeOf(context).center(Offset.zero);
    final top = math.max(
      available.top,
      math.min(screenCenter.dy - side / 2, available.bottom - side),
    );
    final square = Rect.fromLTWH(
      ((math.min(area.center.dx - side / 2, available.right - side)) * ratio)
              .round() /
          ratio,
      (top * ratio).round() / ratio,
      side,
      side,
    );
    final window = MediaQuery.sizeOf(context);
    const colors = VaultColors.dark;
    final chrome = Stack(
      children: [
        Positioned(
          top: area.top + 5,
          right: window.width - area.right + (rail ? 8 : 18),
          child: Pressable(
            identifier: VaultSemanticIds.qrCloseFullscreen,
            semanticLabel: ScreenCopy.closeFullscreenQr,
            onPressed: _close,
            child: SizedBox.square(
              dimension: VaultSizing.iconTarget,
              child: Center(
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: colors.isDark
                        ? colors.surfaceSunken
                        : colors.surface,
                  ),
                  alignment: Alignment.center,
                  child: VaultIcon(
                    VaultGlyph.close,
                    size: 22,
                    color: colors.ink,
                  ),
                ),
              ),
            ),
          ),
        ),
        if (controls)
          Positioned(
            top: rail
                ? math.max(area.top + 60, area.center.dy - 52)
                : math.min(square.bottom + 38, area.bottom - 50),
            left: rail ? area.right - 57 : area.left,
            width: rail ? 50 : area.width,
            height: rail ? 104 : 50,
            child: Center(
              child: _FullscreenPlayback(
                vertical: rail,
                playing: widget.playing,
                onTogglePlaying: widget.onTogglePlaying,
                onNext: widget.onNext,
              ),
            ),
          ),
      ],
    );
    // Only geometry travels. Read the current owner on every build, including
    // when playback advances during a transition. Never fade the QR itself.
    return Material(
      type: MaterialType.transparency,
      child: AnimatedBuilder(
        animation: _motion,
        child: chrome,
        builder: (context, child) {
          if (widget.frame.isClosed) {
            return const ColoredBox(color: Colors.black);
          }
          final t = Curves.easeInOutCubic.transform(_motion.value);
          final padding = widget.padding * (1 - t);
          return ColoredBox(
            color: Colors.black.withValues(alpha: t),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Opacity(opacity: t, alwaysIncludeSemantics: true, child: child),
                Positioned.fromRect(
                  rect: Rect.lerp(origin, square, t)!,
                  child: _action(
                    expanded: true,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(
                        VaultRadius.card + (18 - VaultRadius.card) * t,
                      ),
                      child: ColoredBox(
                        color: Colors.white,
                        child: Padding(
                          padding: EdgeInsets.all(padding),
                          child: _matrix(
                            context,
                            padding: padding,
                            pixelRatio: t == 1 ? ratio : null,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _FullscreenPlayback extends StatelessWidget {
  const _FullscreenPlayback({
    required this.vertical,
    required this.playing,
    required this.onTogglePlaying,
    required this.onNext,
  });

  final bool vertical, playing;
  final VoidCallback onTogglePlaying, onNext;

  @override
  Widget build(BuildContext context) {
    const colors = VaultColors.dark;
    Widget action(
      String id,
      String key,
      String label,
      String semantics,
      VaultGlyph glyph,
      VoidCallback onPressed,
    ) => Expanded(
      child: Pressable(
        key: ValueKey(key),
        identifier: id,
        semanticLabel: semantics,
        onPressed: onPressed,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: vertical
                ? VaultIcon(glyph, size: 20, color: colors.ink)
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        VaultIcon(glyph, size: 18, color: colors.ink),
                        const SizedBox(width: 6),
                        Text(
                          label,
                          style: context.type.textLink.copyWith(
                            color: colors.ink,
                            fontSize: 15,
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
    return Container(
      width: 226,
      decoration: ShapeDecoration(
        shape: const StadiumBorder(),
        color: colors.isDark ? colors.surfaceSunken : colors.surface,
      ),
      child: Flex(
        direction: vertical ? Axis.vertical : Axis.horizontal,
        children: [
          action(
            playing ? VaultSemanticIds.qrPause : VaultSemanticIds.qrPlay,
            'qr-frame-play-pause',
            playing ? ScreenCopy.pause : ScreenCopy.play,
            playing ? ScreenCopy.pauseQr : ScreenCopy.playQr,
            playing ? VaultGlyph.pause : VaultGlyph.play,
            onTogglePlaying,
          ),
          Container(
            height: vertical ? 1 : 18,
            width: vertical ? 18 : 1,
            color: colors.ink.withValues(alpha: .22),
          ),
          action(
            VaultSemanticIds.qrNextFrame,
            'qr-frame-next',
            ScreenCopy.next,
            ScreenCopy.nextFrame,
            VaultGlyph.skipNext,
            onNext,
          ),
        ],
      ),
    );
  }
}

class _ExpandMark extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final arrow = VaultIcon(
      VaultGlyph.arrowOutward,
      size: 16,
      color: context.colors.inkSecondary,
    );
    return SizedBox.square(
      dimension: 20,
      child: Stack(
        children: [
          Positioned(top: -1, right: -1, child: arrow),
          Positioned(
            bottom: -1,
            left: -1,
            child: RotatedBox(quarterTurns: 2, child: arrow),
          ),
        ],
      ),
    );
  }
}
