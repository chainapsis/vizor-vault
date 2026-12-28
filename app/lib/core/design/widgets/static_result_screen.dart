import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import 'result_badge.dart';
import 'result_scaffold.dart';
import 'step_progress.dart';
import 'vault_result.dart';
import 'vault_window_layout.dart';

/// A fixed outcome with at most one caller-owned action. The route owns Back.
class StaticResultScreen extends StatelessWidget {
  StaticResultScreen.badge({
    super.key,
    this.identifier,
    required ResultTone tone,
    required String title,
    required String detail,
    StepPosition? progress,
    Widget? action,
  }) : _hasAction = action != null,
       _result = ResultScaffold(
         progress: progress,
         hero: ResultBadge(tone: tone),
         title: title,
         detail: detail,
         handlesSystemBack: false,
         actions: [?action],
       );

  StaticResultScreen.closeOnly({
    super.key,
    this.identifier,
    required String title,
    required String detail,
    required VaultResultAction action,
  }) : _hasAction = true,
       _result = VaultResult(
         variant: VaultResultVariant.closeOnly,
         title: title,
         detail: detail,
         handlesSystemBack: false,
         primaryAction: action,
       );

  final String? identifier;
  final bool _hasAction;
  final Widget _result;

  @override
  Widget build(BuildContext context) => VaultTaskFrame(
    backgroundColor: context.colors.canvas,
    // A disabled action still occupies its dock.
    minimum: VaultTaskMinimum.withContent(
      context,
      22,
      fixedHeight:
          VaultTaskMinimum.bar + (_hasAction ? VaultTaskMinimum.dock : 0),
    ),
    child: identifier == null
        ? _result
        : Semantics(identifier: identifier, container: true, child: _result),
  );
}
