part of 'step_scaffold.dart';

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.showBack,
    required this.progress,
    this.close = false,
    this.closeIdentifier,
    this.onAction,
    this.backFenced = false,
    required this.height,
    this.title,
    this.navigationControl,
    this.navigationAtEnd = false,
    this.trailing,
  });

  final bool showBack;
  final StepPosition? progress;
  final bool close;
  final String? closeIdentifier;
  final VoidCallback? onAction;
  final bool backFenced;
  final String? title;
  final double height;
  final Widget? navigationControl;
  final bool navigationAtEnd;
  final Widget? trailing;

  static double heightFor(BuildContext context, String? title) {
    if (title == null) return 52;
    final painter =
        TextPainter(
          text: TextSpan(
            text: title,
            style: MediaQuery.boldTextOf(context)
                ? context.type.headline.copyWith(fontWeight: FontWeight.bold)
                : context.type.headline,
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(
          maxWidth: math.max(
            1,
            MediaQuery.sizeOf(context).width -
                MediaQuery.paddingOf(context).horizontal -
                116,
          ),
        );
    final height = math.max(52.0, painter.height + 12);
    painter.dispose();
    return height;
  }

  @override
  Widget build(BuildContext context) {
    final canPop =
        showBack &&
        (onAction != null || (ModalRoute.of(context)?.canPop ?? false));
    final control =
        navigationControl ??
        (close
            ? CloseButtonRound(identifier: closeIdentifier, onPressed: onAction)
            : canPop
            ? BackChevron(onPressed: onAction, enabled: !backFenced)
            : null);
    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            SizedBox(width: 48, child: navigationAtEnd ? null : control),
            Expanded(
              child: Center(
                child: progress != null
                    ? StepProgress(position: progress!)
                    : title == null
                    ? null
                    : Semantics(
                        header: true,
                        child: Text(
                          title!,
                          textAlign: TextAlign.center,
                          style: context.type.headline.copyWith(
                            color: context.colors.ink,
                          ),
                        ),
                      ),
              ),
            ),
            SizedBox(width: 48, child: navigationAtEnd ? control : trailing),
          ],
        ),
      ),
    );
  }
}

/// Round back button. On iOS the edge swipe  does the same.
class BackChevron extends StatelessWidget {
  const BackChevron({
    super.key,
    this.onPressed,
    this.identifier = VaultSemanticIds.actionBack,
    this._semanticLabel,
    this.enabled = true,
  });

  final VoidCallback? onPressed;
  final String identifier;

  final String? _semanticLabel;
  String get semanticLabel => _semanticLabel ?? ShellCopy.back;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final apple = Theme.of(context).platform == TargetPlatform.iOS;
    return Pressable(
      identifier: identifier,
      semanticLabel: semanticLabel,
      scale: 0.92,
      onPressed: enabled
          ? onPressed ?? () => Navigator.of(context).maybePop()
          : null,
      builder: (context, pressed) => VaultCircularButton(
        decoration: _roundButton(c, pressed: pressed),
        child: apple
            ? VaultIcon.headerBack(size: VaultIcons.backSize, color: c.ink)
            : VaultIcon(
                VaultGlyph.back,
                size: VaultIcons.backSize,
                color: c.ink,
              ),
      ),
    );
  }
}

/// Round close button, the twin of [BackChevron], for screens that finish or
/// cancel a task.
class CloseButtonRound extends StatelessWidget {
  const CloseButtonRound({
    super.key,
    this.identifier,
    this.onPressed,
    this._semanticLabel,
    this.enabled = true,
  });

  final String? identifier;
  final VoidCallback? onPressed;

  final String? _semanticLabel;
  String get semanticLabel => _semanticLabel ?? ScreenCopy.close;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Pressable(
      identifier: identifier,
      semanticLabel: semanticLabel,
      scale: 0.92,
      onPressed: enabled
          ? onPressed ?? () => Navigator.of(context).maybePop()
          : null,
      builder: (context, pressed) => VaultCircularButton(
        decoration: _roundButton(c, pressed: pressed, enabled: enabled),
        child: Icon(
          VaultIcons.close,
          size: 20,
          color: enabled ? c.ink : c.inkSecondary,
        ),
      ),
    );
  }
}

/// A round top-bar action that matches [CloseButtonRound].
class HeaderIconButton extends StatelessWidget {
  const HeaderIconButton({
    super.key,
    required this.glyph,
    required this.semanticLabel,
    required this.onPressed,
    this.identifier,
  });

  final VaultGlyph glyph;
  final String semanticLabel;
  final VoidCallback? onPressed;
  final String? identifier;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = onPressed != null;
    return Pressable(
      identifier: identifier,
      semanticLabel: semanticLabel,
      scale: 0.92,
      onPressed: onPressed,
      builder: (context, pressed) => SizedBox.square(
        dimension: 48,
        child: Center(
          child: Container(
            width: 40,
            height: 40,
            decoration: _roundButton(c, pressed: pressed, enabled: enabled),
            child: Center(
              child: VaultIcon(
                glyph,
                size: 20,
                color: enabled ? c.ink : c.inkSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

BoxDecoration _roundButton(
  VaultColors c, {
  required bool pressed,
  bool enabled = true,
}) => BoxDecoration(
  color: pressed || !enabled ? c.surfaceSunken : c.surface,
  shape: BoxShape.circle,
  boxShadow: enabled ? VaultShadows.raised(c) : null,
);
