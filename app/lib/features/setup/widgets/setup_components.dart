import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/app_theme.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/widgets/step_progress.dart';

// The first segment continues through the native Lock and Back up screens,
// then Name and Connect.
StepPosition setupPreparationProgress(double fraction) =>
    StepPosition(index: 0, count: 5, fraction: fraction, label: 'Prepare');

TextStyle setupBodyStyle(
  BuildContext context, {
  bool secondary = false,
  FontWeight weight = FontWeight.w400,
}) => TextStyle(
  fontFamily: VaultType.uiFamily,
  fontSize: 16,
  height: 25 / 16,
  letterSpacing: -.21,
  fontWeight: weight,
  color: secondary
      ? context.secondaryText
      : Theme.of(context).colorScheme.onSurface,
);

TextStyle setupHeadingStyle(BuildContext context) =>
    VaultType.topBar.copyWith(color: Theme.of(context).colorScheme.onSurface);
