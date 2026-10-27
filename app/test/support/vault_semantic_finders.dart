import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Finds the widget that owns a stable app semantic identifier.
///
/// Visible-copy assertions stay separate from control lookup so wording can be
/// tested without also acting as the control's identity.
Finder vaultControl(String identifier) => find.byWidgetPredicate(
  (widget) => widget is Semantics && widget.properties.identifier == identifier,
  description: 'control with semantic identifier "$identifier"',
);

/// Finds the semantics node exported for an app control.
SemanticsFinder vaultSemanticsControl(String identifier) =>
    find.semantics.byPredicate(
      (node) => node.identifier == identifier,
      describeMatch: (plurality) =>
          '${plurality.name} control with semantic identifier "$identifier"',
    );
