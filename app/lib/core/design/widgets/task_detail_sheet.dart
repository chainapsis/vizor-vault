part of 'task_components.dart';

/// Shares the same route and dismissal fence with multi-step sheet contents.
Future<T?> showVaultSheet<T>(
  BuildContext context, {
  required Widget Function(BuildContext, VoidCallback?) builder,
  Listenable? dismissalListenable,
  bool Function()? canDismiss,
  T? closeResult,
}) async {
  final sheetMaxHeight = VaultFloatingSheet.maxHeightFor(context);
  final entry = _SheetDismissalEntry<T>(canDismiss?.call() ?? true);
  ModalRoute<T>? route;
  void updateDismissal() =>
      entry.canPopNotifier.value = canDismiss?.call() ?? true;
  dismissalListenable?.addListener(updateDismissal);
  try {
    return await showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      // A guarded editor must not be dragged past its pending Save boundary.
      enableDrag: canDismiss == null,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      elevation: 0,
      barrierColor: VaultSheetTokens.scrim,
      sheetAnimationStyle: VaultMotion.reduced(context)
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: VaultSheetTokens.enter,
              reverseDuration: VaultSheetTokens.exit,
            ),
      constraints: const BoxConstraints(maxWidth: VaultSizing.contentWidth),
      builder: (context) {
        if (canDismiss != null && route == null) {
          route = ModalRoute.of<T>(context);
          route?.registerPopEntry(entry);
        }
        Widget content() {
          final dismissible = canDismiss?.call() ?? true;
          void close() {
            if ((canDismiss?.call() ?? true) &&
                (ModalRoute.isCurrentOf(context) ?? true)) {
              Navigator.of(context).pop(closeResult);
            }
          }

          return PopScope(
            canPop: dismissible,
            child: VaultIosEdgeBack(
              enabled: dismissible,
              onBack: close,
              child: VaultFloatingSheet(
                maxHeight: sheetMaxHeight,
                child: builder(context, dismissible ? close : null),
              ),
            ),
          );
        }

        return dismissalListenable == null
            ? content()
            : ListenableBuilder(
                listenable: dismissalListenable,
                builder: (context, _) => content(),
              );
      },
    );
  } finally {
    dismissalListenable?.removeListener(updateDismissal);
    route?.unregisterPopEntry(entry);
    entry.canPopNotifier.dispose();
  }
}

// Refresh the route fence immediately, before the next painted frame.
class _SheetDismissalEntry<T> extends PopEntry<T> {
  _SheetDismissalEntry(bool initial) : canPopNotifier = ValueNotifier(initial);
  @override
  final ValueNotifier<bool> canPopNotifier;
}

/// Existing detail disclosures render inline when combined in one review sheet.
class VaultInlineDetails extends InheritedWidget {
  const VaultInlineDetails({super.key, required super.child});
  @override
  bool updateShouldNotify(VaultInlineDetails oldWidget) => false;
}

class VaultDetailsRow extends StatelessWidget {
  const VaultDetailsRow({
    super.key,
    required this.label,
    required this.child,
    this.leading,
    this.semanticsIdentifier,
    this.reviewNavigation = false,
  });
  final String label;
  final Widget child;
  final Widget? leading;
  final String? semanticsIdentifier;
  final bool reviewNavigation;

  @override
  Widget build(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<VaultInlineDetails>() != null
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              label,
              style: VaultSheetScope.contains(context)
                  ? VaultSheetTokens.groupTitle
                  : Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            child,
          ],
        )
      : VaultListRow(
          label: label,
          leading: leading,
          semanticsIdentifier: semanticsIdentifier,
          reviewNavigation: reviewNavigation,
          onTap: () =>
              showVaultDetailsSheet<void>(context, title: label, child: child),
        );
}
