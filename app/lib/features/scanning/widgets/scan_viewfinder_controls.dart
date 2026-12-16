part of 'shared_scan_layout.dart';

/// Flashlight hint inside the fullscreen viewfinder, shown only once native
/// state confirms a torch. The hint row is the one accessible Flashlight
/// toggle; the rest of the frame is a larger, semantics-free tap target.
class _ScanTorchHint extends StatelessWidget {
  const _ScanTorchHint({
    required this.controller,
    required this.enabled,
    required this.compact,
    required this.style,
    required this.reveal,
  });
  final QrCameraTorchController controller;
  final bool enabled, compact;
  final TextStyle style;
  final Widget Function(Widget) reveal;

  static const glyphSize = 24.0;

  /// The bracket stroke plus a small gap above the frame's bottom edge.
  static const bottomInset = 4 + VaultSpacing.xs;

  /// Keeps the bare hint legible over bright camera content.
  static const shadows = [
    Shadow(color: Color(0x8C000000), offset: Offset(0, 1), blurRadius: 6),
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (!controller.available) return const SizedBox.shrink();
      final action = enabled && !controller.busy ? controller.toggle : null;
      final on = controller.enabled;
      final glyph = on
          ? const DecoratedBox(
              decoration: ShapeDecoration(
                color: Colors.white,
                shape: CircleBorder(),
                shadows: [
                  BoxShadow(
                    color: Color(0x59000000),
                    offset: Offset(0, 1),
                    blurRadius: 6,
                  ),
                ],
              ),
              child: SizedBox.square(
                dimension: glyphSize,
                child: Center(
                  child: VaultIcon(
                    VaultGlyph.flashlight,
                    size: 20,
                    color: Colors.black,
                  ),
                ),
              ),
            )
          : Stack(
              alignment: Alignment.center,
              children: [
                Transform.translate(
                  offset: shadows.single.offset,
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 2.5, sigmaY: 2.5),
                    child: VaultIcon(
                      VaultGlyph.flashlight,
                      size: glyphSize,
                      color: shadows.single.color,
                    ),
                  ),
                ),
                VaultIcon(
                  VaultGlyph.flashlight,
                  size: glyphSize,
                  color: Colors.white.withValues(alpha: .85),
                ),
              ],
            );
      return Stack(
        fit: StackFit.expand,
        children: [
          ExcludeSemantics(
            child: GestureDetector(
              key: const ValueKey('scan-torch-frame-tap'),
              behavior: HitTestBehavior.opaque,
              onTap: action,
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.only(bottom: bottomInset),
              child: reveal(
                Semantics(
                  key: const ValueKey(VaultSemanticIds.scanFlashlight),
                  identifier: VaultSemanticIds.scanFlashlight,
                  label: ScreenCopy.flashlight,
                  button: true,
                  toggled: on,
                  enabled: action != null,
                  onTap: action,
                  excludeSemantics: true,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: action,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: VaultSizing.iconTarget,
                        minHeight: VaultSizing.iconTarget,
                      ),
                      child: Opacity(
                        opacity: enabled ? 1 : .38,
                        child: Swap(
                          duration: VaultMotion.reduced(context)
                              ? Duration.zero
                              : VaultMotion.quick,
                          child: Row(
                            key: ValueKey(('scan-torch-hint', on, compact)),
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              glyph,
                              if (!compact) ...[
                                const SizedBox(width: VaultSpacing.xs),
                                Text(
                                  on
                                      ? ScreenCopy.scanFlashlightHintOn
                                      : ScreenCopy.scanFlashlightHint,
                                  key: const ValueKey('scan-torch-hint-label'),
                                  maxLines: 1,
                                  softWrap: false,
                                  style: style,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

class _ScanCloseControl extends StatelessWidget {
  const _ScanCloseControl({
    required this.label,
    required this.identifier,
    required this.onPressed,
    this.icon = const VaultIcon(VaultGlyph.close, size: 20),
    this.showCancelPill = false,
    this.foreground = Colors.white,
  });
  final String label, identifier;
  final VoidCallback? onPressed;
  final Widget icon;
  final Color foreground;
  final bool showCancelPill;
  @override
  Widget build(BuildContext context) => Semantics(
    key: ValueKey(identifier),
    identifier: identifier,
    label: label,
    button: true,
    enabled: onPressed != null,
    onTap: onPressed,
    excludeSemantics: true,
    child: showCancelPill
        ? Theme(
            data: buildAppTheme(
              Brightness.dark,
              platform: Theme.of(context).platform,
            ),
            child: foundation.VaultButton(
              label: ScreenCopy.cancel,
              onPressed: onPressed,
            ),
          )
        : IconButton(
            onPressed: onPressed,
            icon: VaultCircularButton(
              targetSize: 44,
              child: Opacity(opacity: onPressed == null ? .38 : 1, child: icon),
            ),
            style: IconButton.styleFrom(
              foregroundColor: foreground,
              padding: EdgeInsets.zero,
              minimumSize: const Size.square(44),
              maximumSize: const Size.square(44),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
  );
}
