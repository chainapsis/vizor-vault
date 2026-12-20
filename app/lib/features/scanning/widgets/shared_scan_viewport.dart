part of 'shared_scan_layout.dart';

class SharedScanViewport extends StatelessWidget {
  const SharedScanViewport({
    super.key,
    required this.camera,
    required this.message,
    this.contextLabel,
    this.progress,
    this.fragmentCounts,
    this.verifying = false,
    this.mutedCorners = false,
    this.progressStrokeWidth = 4,
    this.onProgressComplete,
    this.completionVisual,
    this.maxSide = double.infinity,
    this.maxHeight = double.infinity,
    this.compactHeight = false,
    this.title = ScreenCopy.scanRequest,
    this.closeControl,
    this.torch,
    this.torchEnabled = false,
    this.extraActions,
    this.fullScreen = false,
    this.addressViewfinder = false,
    this.viewfinderNotice = false,
    this.connectionStatus,
  });
  final Widget camera;
  final String message, title;
  final String? contextLabel;
  final double? progress;
  final ({int received, int expected})? fragmentCounts;
  final bool verifying, mutedCorners, compactHeight;
  final double progressStrokeWidth;
  final VoidCallback? onProgressComplete;
  final ScanCompletionVisual? completionVisual;
  final double maxSide, maxHeight;
  final Widget? closeControl, extraActions;

  /// The fullscreen viewfinder's only flashlight entry point.
  final QrCameraTorchController? torch;
  final bool torchEnabled;
  final bool fullScreen, addressViewfinder, viewfinderNotice;
  final String? connectionStatus;
  double? get effectiveProgress =>
      verifying || completionVisual?.received == true ? 1 : progress;

  int? get displayPercent => effectiveProgress == null
      ? null
      : (effectiveProgress! * 100).floor().clamp(0, 100);
  int? get announcementPercent =>
      displayPercent == null ? null : (displayPercent! ~/ 25) * 25;
  String get statusLabel =>
      completionVisual?.verifyingOverlay == true ||
          (completionVisual == null && verifying)
      ? (addressViewfinder
            ? ScreenCopy.checkingAddress
            : ScreenCopy.checkingRequest)
      : ScreenCopy.receivingRequestLabel;
  String get semanticsMessage =>
      completionVisual != null && announcementPercent != null
      ? '$statusLabel · $announcementPercent%'
      : verifying
      ? message
      : announcementPercent == null
      ? message
      : ScreenCopy.receivingRequest(announcementPercent!);

  double _height(
    BuildContext context,
    String text,
    TextStyle style,
    double width,
  ) {
    final p = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: width);
    final h = p.height;
    p.dispose();
    return h;
  }

  Size _size(BuildContext context, String text, TextStyle style) {
    final p = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final size = p.size;
    p.dispose();
    return size;
  }

  @override
  Widget build(BuildContext context) {
    final width = maxSide.isFinite ? maxSide : MediaQuery.sizeOf(context).width;
    final availableHeight = maxHeight.isFinite
        ? maxHeight
        : MediaQuery.sizeOf(context).height;
    final height = fullScreen
        ? availableHeight
        : math.min(694.0, availableHeight);
    final insets = fullScreen
        ? MediaQuery.viewPaddingOf(context)
        : EdgeInsets.zero;
    final warningStyle = context.type.callout.copyWith(
      color: Colors.white,
      fontWeight: FontWeight.w500,
    );
    final warning = connectionStatus;
    final warningHeight = warning != null
        ? 24 + _height(context, warning, warningStyle, math.max(1, width - 106))
        : 0.0;
    final titleTop = math.max(height >= 650 ? 84.0 : 24.0, 24 + warningHeight);
    final scaler = MediaQuery.textScalerOf(context);
    final headingInset = fullScreen ? 24.0 : 32.0;
    final headingWidth = width - 2 * headingInset;
    var heading = balancedTitleLayout(
      title: title,
      style: context.type.title2.copyWith(color: Colors.white),
      scaler: scaler,
      direction: Directionality.of(context),
      maxWidth: headingWidth,
    ).style;
    // A short camera card reserves space for both the camera and a readable
    // status viewport. Only its display heading fits down to the body floor.
    if (height < 650) {
      while (_height(context, title, heading, headingWidth) > 72 &&
          heading.fontSize! > 16) {
        heading = heading.copyWith(
          fontSize: math.max(16, heading.fontSize! - .25),
        );
      }
    }
    final titleHeight = _height(context, title, heading, headingWidth);
    const status = TextStyle(
      fontFamily: 'Geist',
      fontSize: 16,
      fontWeight: FontWeight.w600,
      height: 22 / 16,
      letterSpacing: 0,
      color: Colors.white,
    );
    final statusBudget = math.min(
      height * .29,
      math.max(88.0, scaler.scale(22) * 3),
    );
    final safetyStyle = context.type.callout.copyWith(color: Colors.white70);
    final viewfinderStatusStyle = safetyStyle.copyWith(
      fontWeight: FontWeight.w500,
    );
    // Only the address scan keeps a caption above Cancel; the request scan
    // gives that space to its status area.
    final safety = fullScreen && addressViewfinder && contextLabel == null
        ? ScreenCopy.addressQrOnly
        : null;
    final safetyHeight = safety == null
        ? 0.0
        : _height(context, safety, safetyStyle, width - 48);
    final controlHeight = fullScreen
        ? math.max(54.0, scaler.scale(22) + 24)
        : 52.0;
    final controlsTop = fullScreen
        ? height - insets.bottom - 18 - controlHeight
        : height - 72;
    final statusBottom =
        controlsTop - 16 - (safety == null ? 0 : safetyHeight + 16);
    final fullScreenMinTop = insets.top + 12 + warningHeight;
    // Reserve the request round label up front. Once an address is selected,
    // its wallet and network can wrap above the checking status.
    final labelBudget = !addressViewfinder
        ? scaler.scale(22) + 8
        : contextLabel == null
        ? 0.0
        : _height(context, contextLabel!, status, width - 48) + 8;
    final viewfinderStatusBudget = scaler.scale(22) + 22 + labelBudget;
    final fullScreenSide = math.min(
      math.min(width * .65, 300.0),
      math.max(
        80.0,
        statusBottom - fullScreenMinTop - viewfinderStatusBudget - 28,
      ),
    );
    final side = math.min(
      math.min(256.0, width - 64),
      math.max(
        100.0,
        height - titleTop - titleHeight - 16 - 16 - statusBudget - 88,
      ),
    );
    final minimumWindowTop = titleTop + titleHeight + 16;
    final latestWindowTop = height - 72 - 16 - statusBudget - 16 - side;
    final windowTop = math.max(
      minimumWindowTop,
      math.min((height - side) / 2 - 10, latestWindowTop),
    );
    final viewfinderSize = fullScreen ? fullScreenSide : side;
    final viewfinderTop = fullScreen
        ? math.max(
            fullScreenMinTop,
            math.min(
              (height - fullScreenSide) / 2,
              statusBottom - viewfinderStatusBudget - 28 - fullScreenSide,
            ),
          )
        : windowTop;
    final window = Rect.fromLTWH(
      (width - viewfinderSize) / 2,
      viewfinderTop,
      viewfinderSize,
      viewfinderSize,
    );
    final statusTop = window.bottom + (fullScreen ? 28 : 16);
    final torchHint = fullScreen ? torch : null;
    final hintStyle = context.type.callout.copyWith(
      color: Colors.white70,
      fontWeight: FontWeight.w500,
      shadows: _ScanTorchHint.shadows,
    );
    // The label stays on one line inside the frame and clear of the centered
    // title; otherwise, and while a request is being read, only the glyph shows.
    final hintLabel = torchHint == null
        ? Size.zero
        : [
            _size(context, ScreenCopy.scanFlashlightHint, hintStyle),
            _size(context, ScreenCopy.scanFlashlightHintOn, hintStyle),
          ].reduce(
            (a, b) =>
                Size(math.max(a.width, b.width), math.max(a.height, b.height)),
          );
    final hintRowHeight = math.max(
      VaultSizing.iconTarget,
      math.max(_ScanTorchHint.glyphSize, hintLabel.height),
    );
    final hintLabelFits =
        _ScanTorchHint.glyphSize + VaultSpacing.xs + hintLabel.width <=
            window.width - 2 * VaultSpacing.lg &&
        window.bottom - _ScanTorchHint.bottomInset - hintRowHeight >=
            window.center.dy + titleHeight / 2;
    final hintCompact =
        !hintLabelFits || effectiveProgress != null || contextLabel != null;
    final label = effectiveProgress == null ? message : statusLabel;
    final showCameraGuidance =
        !verifying &&
        completionVisual?.verifyingOverlay != true &&
        completionVisual?.received != true;
    final statusSemantics = contextLabel == null
        ? semanticsMessage
        : ScreenCopy.scanSemantics(contextLabel!, semanticsMessage);
    return _RequestViewfinderMotion(
      enabled: fullScreen,
      reading:
          progress != null ||
          verifying ||
          completionVisual?.received == true ||
          completionVisual?.verifyingOverlay == true,
      builder: (motion) => SizedBox(
        key: const ValueKey('scan-modal-card'),
        width: width,
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              key: const ValueKey('shared-scan-black-backing'),
              color: fullScreen ? Colors.black : VaultColors.dark.surface,
            ),
            ExcludeSemantics(child: ExcludeFocus(child: camera)),
            if (!fullScreen)
              IgnorePointer(
                child: CustomPaint(painter: _ScanCardShade(window)),
              ),
            if (completionVisual case final visual?)
              AnimatedBuilder(
                animation: visual.backdrop ?? kAlwaysDismissedAnimation,
                builder: (_, _) => ColoredBox(
                  key: const ValueKey('scan-completion-dim'),
                  color: (fullScreen ? Colors.black : VaultColors.light.ink)
                      .withValues(alpha: .6 * visual.backdropProgress),
                ),
              ),
            if (completionVisual == null && verifying)
              const IgnorePointer(
                child: ColoredBox(color: VaultColors.cameraVerifyingScrim),
              ),
            if (warning != null)
              Positioned(
                top: insets.top + 12,
                left: 24,
                right: 24,
                child: _ViewfinderConnectionNote(
                  label: warning,
                  style: warningStyle,
                ),
              ),
            Positioned(
              top: fullScreen ? window.center.dy - titleHeight / 2 : titleTop,
              left: headingInset,
              right: headingInset,
              child: motion.prompt(
                Semantics(
                  identifier: VaultSemanticIds.scanViewfinderHeading,
                  label: title,
                  excludeSemantics: true,
                  header: true,
                  child: Text(
                    title,
                    textAlign: TextAlign.center,
                    style: heading,
                  ),
                ),
              ),
            ),
            Positioned.fromRect(
              rect: window,
              child: IgnorePointer(
                child: SizedBox.expand(
                  key: const ValueKey('scan-viewport-square'),
                  child: motion.brackets(
                    AnimatedBuilder(
                      animation:
                          completionVisual?.backdrop ??
                          kAlwaysDismissedAnimation,
                      builder: (_, child) => Opacity(
                        key: const ValueKey('scan-completion-corners'),
                        opacity: fullScreen || completionVisual == null
                            ? 1
                            : 1 - completionVisual!.backdropProgress,
                        child: child,
                      ),
                      child: _ScanCorners(
                        window: Offset.zero & window.size,
                        torch: torchHint,
                        color:
                            !fullScreen &&
                                completionVisual == null &&
                                (mutedCorners || verifying)
                            ? VaultColors.light.inkTertiary
                            : Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (torchHint != null)
              Positioned.fromRect(
                rect: window,
                child: _ScanTorchHint(
                  controller: torchHint,
                  enabled: torchEnabled,
                  compact: hintCompact,
                  style: hintStyle,
                  reveal: motion.prompt,
                ),
              ),
            Positioned(
              top: statusTop,
              left: 24,
              right: 24,
              height: math.max(1.0, statusBottom - statusTop),
              child: Semantics(
                container: true,
                liveRegion: true,
                label: statusSemantics,
                value: showCameraGuidance && !addressViewfinder
                    ? ScreenCopy.scanKeepCameraGuidance
                    : null,
                child: ExcludeSemantics(
                  child: ClipRect(
                    child: SingleChildScrollView(
                      key: const ValueKey('scan-status-scroll'),
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Column(
                        children: [
                          if (contextLabel != null) ...[
                            Text(
                              contextLabel!,
                              key: const ValueKey('shared-scan-context-slot'),
                              style: status,
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 8),
                          ],
                          if (fullScreen && effectiveProgress != null) ...[
                            AnimatedBuilder(
                              animation:
                                  completionVisual?.pulse ??
                                  kAlwaysDismissedAnimation,
                              builder: (_, _) => ScanProgressBar(
                                key: const ValueKey('scan-progress-follower'),
                                progress: effectiveProgress!,
                                width: window.width,
                                strokeWidth:
                                    completionVisual?.strokeWidth ??
                                    progressStrokeWidth,
                                onProgressComplete: onProgressComplete,
                              ),
                            ),
                            const SizedBox(height: 14),
                            if (statusLabel == ScreenCopy.checkingRequest ||
                                statusLabel == ScreenCopy.checkingAddress)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      addressViewfinder
                                          ? ScreenCopy.checkingAddress
                                          : '${ScreenCopy.checkingRequest}…',
                                      style: viewfinderStatusStyle,
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                                ],
                              )
                            else if (fragmentCounts case final count?
                                when count.received < count.expected)
                              Text(
                                '${count.received} of ${count.expected} parts',
                                style: viewfinderStatusStyle,
                                textAlign: TextAlign.center,
                              )
                            else
                              Text(
                                label,
                                style: viewfinderStatusStyle,
                                textAlign: TextAlign.center,
                              ),
                          ] else if (fullScreen && viewfinderNotice)
                            Text(
                              message,
                              style: viewfinderStatusStyle,
                              textAlign: TextAlign.center,
                            )
                          else if (!fullScreen && completionVisual == null)
                            Text(
                              label,
                              key: const ValueKey('shared-scan-message-slot'),
                              style: status,
                              textAlign: TextAlign.center,
                            )
                          else if (!fullScreen)
                            AnimatedSwitcher(
                              key: const ValueKey('shared-scan-message-slot'),
                              duration: VaultMotion.reduced(context)
                                  ? Duration.zero
                                  : const Duration(milliseconds: 140),
                              child: Text(
                                label,
                                key: ValueKey(label),
                                style: status,
                                textAlign: TextAlign.center,
                              ),
                            ),
                          if (!fullScreen && effectiveProgress != null)
                            Text(
                              '$displayPercent%',
                              key: const ValueKey(
                                'shared-scan-progress-percent',
                              ),
                              style: status,
                            ),
                          if (!fullScreen && effectiveProgress != null) ...[
                            const SizedBox(height: 16),
                            AnimatedBuilder(
                              animation:
                                  completionVisual?.pulse ??
                                  kAlwaysDismissedAnimation,
                              builder: (_, _) => ScanProgressBar(
                                key: const ValueKey('scan-progress-follower'),
                                progress: effectiveProgress!,
                                strokeWidth:
                                    completionVisual?.strokeWidth ??
                                    progressStrokeWidth,
                                onProgressComplete: onProgressComplete,
                              ),
                            ),
                          ],
                          if (showCameraGuidance && !fullScreen) ...[
                            const SizedBox(height: 12),
                            const Text(
                              ScreenCopy.scanKeepCameraGuidance,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontFamily: 'Geist',
                                fontSize: 16,
                                height: 22 / 16,
                                fontWeight: FontWeight.w500,
                                color: Colors.white,
                              ),
                            ),
                          ],
                          ?extraActions,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (safety != null)
              Positioned(
                top: controlsTop - safetyHeight - 16,
                left: 24,
                right: 24,
                child: motion.footer(
                  Text(safety, textAlign: TextAlign.center, style: safetyStyle),
                ),
              ),
            if (closeControl != null)
              Positioned(
                top: controlsTop,
                left: window.left,
                right: width - window.right,
                child: motion.footer(
                  Center(
                    child: IconTheme(
                      data: const IconThemeData(color: Colors.white),
                      child: Theme(
                        data: Theme.of(context).copyWith(
                          iconButtonTheme: IconButtonThemeData(
                            style: IconButton.styleFrom(
                              foregroundColor: Colors.white,
                            ),
                          ),
                        ),
                        child: SizedBox(
                          width: window.width,
                          child: closeControl!,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
