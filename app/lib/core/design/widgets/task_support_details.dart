part of 'task_components.dart';

/// Opens explanations on demand without changing a private operation's owner.
Future<T?> showVaultDetailsSheet<T>(
  BuildContext context, {
  required String title,
  required Widget child,
  Listenable? dismissalListenable,
  bool Function()? canDismiss,
  String closeLabel = ScreenCopy.close,
  String closeIdentifier = VaultSemanticIds.actionClose,
  Key? closeKey,
  T? closeResult,
}) => showVaultSheet<T>(
  context,
  dismissalListenable: dismissalListenable,
  canDismiss: canDismiss,
  closeResult: closeResult,
  builder: (context, onClose) => VaultSheetContents(
    title: title,
    closeLabel: closeLabel,
    closeIdentifier: closeIdentifier,
    closeKey: closeKey,
    onClose: onClose,
    child: child,
  ),
);

/// One support entry: inline in a sheet, a details sheet from a page.
class VaultSupportDetails extends StatefulWidget {
  const VaultSupportDetails({
    super.key,
    required this.details,
    this.onRouteChanged,
  });

  final Widget details;

  /// The observer used by the screen owner to retire this exact sheet route.
  final ValueChanged<ModalRoute<void>?>? onRouteChanged;

  @override
  State<VaultSupportDetails> createState() => _VaultSupportDetailsState();
}

class _VaultSupportDetailsState extends State<VaultSupportDetails> {
  bool _expanded = false;

  Future<void> _open(BuildContext context) async {
    try {
      await showVaultDetailsSheet<void>(
        context,
        title: ScreenCopy.detailsForSupport,
        child: Builder(
          builder: (sheetContext) {
            widget.onRouteChanged?.call(ModalRoute.of<void>(sheetContext));
            return widget.details;
          },
        ),
      );
    } finally {
      widget.onRouteChanged?.call(null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final inline = VaultSheetScope.contains(context);
    final link = VaultIdentifiedSemantics(
      identifier: VaultSemanticIds.reviewSupportDetails,
      child: MergeSemantics(
        child: Semantics(
          expanded: inline ? _expanded : null,
          child: VaultTextLink(
            onPressed: inline
                ? () => setState(() => _expanded = !_expanded)
                : () => _open(context),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 44),
              foregroundColor: context.colors.ink,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    ScreenCopy.detailsForSupport,
                    textAlign: TextAlign.center,
                    style: context.type.textLink,
                  ),
                ),
                const SizedBox(width: 4),
                // In a sheet the details open in place: down when closed,
                // up when open. From a page it opens another sheet: right.
                // Optical alignment: the centered glyph sits on the cap
                // middle; move it down to the lowercase middle of the label.
                Transform.translate(
                  offset: const Offset(0, 1.5),
                  child: AnimatedRotation(
                    turns: !inline ? 0 : (_expanded ? 0.75 : 0.25),
                    duration: VaultMotion.reduced(context)
                        ? Duration.zero
                        : VaultMotion.base,
                    curve: VaultMotion.easeOut,
                    child: const Icon(VaultIcons.chevronRight, size: 18),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!inline) return link;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        link,
        TweenAnimationBuilder<double>(
          tween: Tween(end: _expanded ? 1 : 0),
          duration: VaultMotion.reduced(context)
              ? Duration.zero
              : VaultMotion.base,
          curve: VaultMotion.easeOut,
          builder: (context, reveal, box) => reveal == 0
              ? const SizedBox(width: double.infinity)
              : ClipRect(
                  child: Align(
                    alignment: Alignment.topCenter,
                    heightFactor: reveal,
                    child: Opacity(
                      opacity: reveal,
                      child: SizedBox(width: double.infinity, child: box),
                    ),
                  ),
                ),
          child: Padding(
            padding: const EdgeInsets.only(top: VaultSpace.sm),
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: context.colors.surfaceSunken,
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(VaultRadius.row),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(VaultSpace.md),
                child: DefaultTextStyle.merge(
                  style: context.type.callout.copyWith(
                    color: context.colors.inkSecondary,
                  ),
                  child: widget.details,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Keeps the support link 16 points above the task's action stack.
class VaultSupportActions extends StatelessWidget {
  const VaultSupportActions({super.key, this.details, required this.actions});

  final Widget? details;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (details case final details?) ...[
        VaultSupportDetails(details: details),
        if (actions.isNotEmpty) const SizedBox(height: VaultSpacing.md),
      ],
      for (var i = 0; i < actions.length; i++) ...[
        if (i > 0) const SizedBox(height: VaultSpacing.sm),
        actions[i],
      ],
    ],
  );
}
