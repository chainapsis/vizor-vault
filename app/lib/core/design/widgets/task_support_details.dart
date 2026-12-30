part of 'task_components.dart';

/// Opens explanations on demand without changing a private operation's owner.
Future<T?> showVaultDetailsSheet<T>(
  BuildContext context, {
  required String title,
  required Widget child,
  bool retireOnExit = false,
  Listenable? dismissalListenable,
  bool Function()? canDismiss,
  String closeLabel = ScreenCopy.close,
  String closeIdentifier = VaultSemanticIds.actionClose,
  Key? closeKey,
  T? closeResult,
}) => showVaultSheet<T>(
  context,
  retireOnExit: retireOnExit,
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

/// Keep the diagnostic in its owning page or sheet.
class VaultSupportDetails extends StatefulWidget {
  const VaultSupportDetails({super.key, required this.details});

  final Widget details;

  @override
  State<VaultSupportDetails> createState() => _VaultSupportDetailsState();
}

class _VaultSupportDetailsState extends State<VaultSupportDetails> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DetailsLink(
          label: ScreenCopy.detailsForSupport,
          identifier: VaultSemanticIds.reviewSupportDetails,
          onPressed: () => setState(() => _expanded = !_expanded),
          expanded: _expanded,
        ),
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
        if (actions.isNotEmpty) const SizedBox(height: VaultSpace.md),
      ],
      for (var i = 0; i < actions.length; i++) ...[
        if (i > 0) const SizedBox(height: VaultSpace.sm),
        actions[i],
      ],
    ],
  );
}
