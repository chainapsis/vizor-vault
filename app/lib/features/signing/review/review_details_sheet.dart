import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/design_tokens.dart';

/// A read-only, full-height child route. The review owner retires this exact
/// route when its immutable review is replaced, covered or no longer reviewable.
Route<void> reviewDetailsSheetRoute(
  BuildContext context,
  WidgetBuilder builder,
) => ModalBottomSheetRoute<void>(
  settings: const RouteSettings(name: 'signing-review-details'),
  builder: (context) => SizedBox.expand(child: builder(context)),
  capturedThemes: InheritedTheme.capture(
    from: context,
    to: Navigator.of(context).context,
  ),
  barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: false,
  backgroundColor: Theme.of(context).scaffoldBackgroundColor,
  shape: const RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(
      top: Radius.circular(VaultSheetTokens.radius),
    ),
  ),
  clipBehavior: Clip.antiAlias,
  sheetAnimationStyle: VaultMotion.reduced(context)
      ? AnimationStyle.noAnimation
      : const AnimationStyle(
          duration: VaultMotion.feedback,
          reverseDuration: VaultMotion.feedback,
        ),
);
