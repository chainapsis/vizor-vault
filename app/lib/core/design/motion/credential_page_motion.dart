import 'package:material_ui/material_ui.dart';

import '../theme/design_tokens.dart';

/// Public presentation only; this clock never admits or retains credential input.
abstract final class CredentialPageMotion {
  static const duration = VaultMotion.disclosure;
  static const returnDuration = VaultMotion.page;
  static const curve = Curves.easeOut;
  static const travel = 24.0;
}

/// Continues the value-free explicit-Lock entrance across native admission.
class CredentialLockEntryScope extends InheritedWidget {
  const CredentialLockEntryScope({
    super.key,
    required this.identity,
    required this.progress,
    required super.child,
  });
  final Object? identity;
  final Animation<double>? progress;

  static CredentialLockEntryScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CredentialLockEntryScope>();

  @override
  bool updateShouldNotify(CredentialLockEntryScope oldWidget) =>
      identity != oldWidget.identity || progress != oldWidget.progress;
}

class CredentialPagePose extends StatelessWidget {
  const CredentialPagePose({
    super.key,
    required this.opacity,
    required this.offset,
    required this.child,
  });
  final Animation<double> opacity, offset;
  final Widget child;

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: opacity,
    alwaysIncludeSemantics: true,
    child: AnimatedBuilder(
      animation: offset,
      child: child,
      builder: (_, child) =>
          Transform.translate(offset: Offset(0, offset.value), child: child),
    ),
  );
}
