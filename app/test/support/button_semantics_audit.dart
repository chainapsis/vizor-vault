import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:ui' show CheckedState, Tristate;

import 'package:flutter/rendering.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/widgets/pressable.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart' as task;
import 'package:vizor_vault/features/setup/widgets/setup_commit_action.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

// TODO: join these pre-existing Material button IDs to their action owners.
// They predate this patch: task_components.dart is identical at 5992311e and
// f69eb8e5; the R05 native gate passed with that unchanged component. Keep the
// six observed screen/ID exceptions explicit rather than relaxing the guard.
const _existingMaterialOwnerSplits = <String, String>{
  'unavailable-home/dark': 'vault.settings.recheck',
  'unavailable-home/light': 'vault.settings.recheck',
  'device-guide/dark': 'vault.setup.back_to_check',
  'device-guide/light': 'vault.setup.back_to_check',
  'exposure-guide/dark': 'vault.setup.back_to_check',
  'exposure-guide/light': 'vault.setup.back_to_check',
};

/// Checks the live accessibility tree rather than widget configuration.
Future<void> expectIndependentControls(
  WidgetTester tester, {
  required String screen,
}) async {
  final semantics = tester.ensureSemantics();
  try {
    // Let delayed entry reveals and the public QR lease reach their painted
    // state without waiting for intentionally busy progress indicators.
    for (var frame = 0; frame < 20; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await _capturePublicSurface(tester, screen);
    _expectIndependentControls(tester, screen: screen);
  } finally {
    semantics.dispose();
  }
}

Future<void> _capturePublicSurface(WidgetTester tester, String screen) async {
  const directory = String.fromEnvironment('BUTTON_SEMANTICS_CAPTURE_DIR');
  if (directory.isEmpty ||
      !(screen.startsWith('wallet full') ||
          screen.startsWith('Security log read failure') ||
          screen.startsWith('Prepare identifier/') ||
          screen.startsWith('Settings Offline check manual') ||
          screen.startsWith('receive/') ||
          screen.startsWith('online-sheet/'))) {
    return;
  }
  final finder = find.byKey(const ValueKey('button-semantics-capture'));
  final boundary = tester.renderObject<RenderRepaintBoundary>(finder);
  final brightness = Theme.of(tester.element(finder)).brightness.name;
  final name =
      '${screen.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '-')}-$brightness';
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('$directory/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void _expectIndependentControls(WidgetTester tester, {required String screen}) {
  final failures = <String>[];
  final facts = <Map<String, Object?>>[];
  final skipped = <Map<String, Object?>>[];
  final existingOwnerSplits = <Map<String, Object?>>[];
  final nodeOwners = <int, String>{};
  final viewport =
      Offset.zero & tester.view.physicalSize / tester.view.devicePixelRatio;

  void check(
    Element element, {
    required String kind,
    required bool enabled,
    String? label,
    String? identifier,
    bool? checked,
    bool? selected,
    Finder? semanticTarget,
  }) {
    final finder = find.byElementPredicate(
      (candidate) => identical(candidate, element),
    );
    final bounds = tester.getRect(finder);
    if (bounds.isEmpty || !bounds.overlaps(viewport)) {
      skipped.add({
        'control': label ?? identifier ?? kind,
        'reason': 'outside viewport',
      });
      return;
    }
    Element? externalOwner;
    var excluded = false;
    var actionsBlocked = false;
    var grouped = false;
    element.visitAncestorElements((ancestor) {
      final widget = ancestor.widget;
      final render = ancestor is RenderObjectElement
          ? ancestor.renderObject
          : null;
      if ((render is RenderAnimatedOpacity &&
              render.opacity.value == 0 &&
              !render.alwaysIncludeSemantics) ||
          (render is RenderOpacity &&
              render.opacity == 0 &&
              !render.alwaysIncludeSemantics)) {
        excluded = true;
        return false;
      }
      if (widget is Semantics &&
          widget.properties.inMutuallyExclusiveGroup == true) {
        grouped = true;
      }
      if (widget is IgnorePointer && widget.ignoring) {
        actionsBlocked = true;
      }
      if (widget is Opacity &&
          widget.opacity == 0 &&
          !widget.alwaysIncludeSemantics) {
        excluded = true;
        return false;
      }
      if (widget is Visibility &&
          !widget.visible &&
          !widget.maintainSemantics) {
        excluded = true;
        return false;
      }
      if (widget is ExcludeSemantics && widget.excluding) {
        excluded = true;
        return false;
      }
      if (widget is Semantics && widget.excludeSemantics) {
        if (widget.properties.onTap != null ||
            widget.properties.button == true) {
          externalOwner = ancestor;
        } else {
          excluded = true;
        }
        return false;
      }
      return true;
    });
    if (excluded) {
      skipped.add({
        'control': label ?? identifier ?? kind,
        'reason': 'intentionally concealed/excluded',
      });
      return;
    }
    final target = externalOwner == null
        ? semanticTarget ?? finder
        : find.byElementPredicate(
            (candidate) => identical(candidate, externalOwner),
          );
    final node = tester.getSemantics(target);
    final data = node.getSemanticsData();
    final flags = data.flagsCollection;
    final name = label ?? data.label;
    final key = '$kind ${identifier ?? name}';
    final errors = <String>[];
    if (data.label.trim().isEmpty) errors.add('missing accessible name');
    if (label != null && externalOwner == null && data.label != label) {
      errors.add('name absorbed/changed');
    }
    if (identifier != null &&
        externalOwner == null &&
        data.identifier != identifier) {
      errors.add('identifier absorbed/changed');
    }
    // An identifier-only wrapper can occupy the same frame while its action
    // silently moves to an unnamed child. Check the owner an ID lookup sees,
    // in addition to the inner control's otherwise correct role and action.
    final identifiedOwners = <Element>[];
    element.visitAncestorElements((ancestor) {
      if (ancestor.widget is Semantics) identifiedOwners.add(ancestor);
      return true;
    });
    identifiedOwners.addAll(
      find.descendant(of: finder, matching: find.byType(Semantics)).evaluate(),
    );
    for (final owner in identifiedOwners) {
      final ownerId = (owner.widget as Semantics).properties.identifier;
      if (ownerId == null || ownerId.startsWith('vault.screen.')) continue;
      final ownerFinder = find.byElementPredicate(
        (candidate) => identical(candidate, owner),
      );
      if (tester.getRect(ownerFinder) != bounds) continue;
      final identified = tester.getSemantics(ownerFinder);
      if (identified.id != node.id || data.identifier != ownerId) {
        final ownerData = identified.getSemanticsData();
        final existingMaterialSplit =
            kind == 'Material VaultButton' &&
            _existingMaterialOwnerSplits[screen] == ownerId &&
            ownerData.label.isEmpty &&
            !ownerData.hasAction(SemanticsAction.tap) &&
            !ownerData.flagsCollection.isButton &&
            ownerData.flagsCollection.isChecked == CheckedState.none;
        if (existingMaterialSplit) {
          existingOwnerSplits.add({'identifier': ownerId, 'control': name});
        } else {
          errors.add('$ownerId: identifier and action have different owners');
        }
      }
    }
    if (checked == null && !flags.isButton) errors.add('missing button role');
    if (checked != null &&
        (flags.isButton ||
            flags.isChecked !=
                (checked ? CheckedState.isTrue : CheckedState.isFalse))) {
      errors.add('checkbox role/state changed');
    }
    if (grouped && !flags.isInMutuallyExclusiveGroup) {
      errors.add('exclusive group state changed');
    }
    if (selected != null &&
        flags.isSelected != (selected ? Tristate.isTrue : Tristate.isFalse)) {
      errors.add('selected state changed');
    }
    if (flags.isEnabled != (enabled ? Tristate.isTrue : Tristate.isFalse)) {
      errors.add('enabled state changed');
    }
    if (data.hasAction(SemanticsAction.tap) != (enabled && !actionsBlocked)) {
      errors.add('tap availability changed');
    }
    if (node.isMergedIntoParent ||
        node.rect.width > bounds.width + 1 ||
        node.rect.height > bounds.height + 1) {
      errors.add('action absorbed into a larger ancestor');
    }
    final previous = nodeOwners[node.id];
    if (previous != null) errors.add('shares node with $previous');
    nodeOwners[node.id] = key;
    facts.add({
      'control': key,
      'node': node.id,
      'name': data.label,
      'identifier': data.identifier,
      'button': flags.isButton,
      'checked': flags.isChecked.toString(),
      'exclusiveGroup': flags.isInMutuallyExclusiveGroup,
      'selected': flags.isSelected.toString(),
      'enabled': flags.isEnabled.toString(),
      'tap': data.hasAction(SemanticsAction.tap),
      'widgetSize': [bounds.width, bounds.height],
      'nodeSize': [node.rect.width, node.rect.height],
      'externalSemanticOwner': externalOwner != null,
      'failures': errors,
    });
    failures.addAll(errors.map((error) => '$key: $error'));
  }

  for (final element in find.byType(Pressable).evaluate()) {
    final widget = element.widget as Pressable;
    check(
      element,
      kind: 'Pressable',
      enabled: widget.onPressed != null,
      label: widget.semanticLabel,
      identifier: widget.identifier,
      checked: widget.checked,
      selected: widget.selected,
    );
  }
  for (final element in find.byType(task.VaultButton).evaluate()) {
    final widget = element.widget as task.VaultButton;
    final finder = find.byElementPredicate(
      (candidate) => identical(candidate, element),
    );
    check(
      element,
      kind: 'Material VaultButton',
      enabled: widget.onPressed != null && !widget.loading,
      label: widget.label,
      semanticTarget: find.descendant(
        of: finder,
        matching: find.byType(FilledButton),
      ),
    );
  }
  for (final element in find.byType(SetupCommitAction).evaluate()) {
    if (!(element.widget as SetupCommitAction).busy) continue;
    check(
      element,
      kind: 'Busy Save action',
      enabled: false,
      label: 'Save vault',
      identifier: VaultSemanticIds.setupCommitBusy,
    );
  }
  final screens = <Map<String, Object?>>[];
  for (final element
      in find
          .byWidgetPredicate(
            (widget) =>
                widget is Semantics &&
                widget.properties.button == true &&
                ((widget.properties.label?.isNotEmpty ?? false) ||
                    (widget.properties.identifier?.isNotEmpty ?? false)),
          )
          .evaluate()) {
    var belongsToAuditedWidget = false;
    element.visitAncestorElements((ancestor) {
      if (ancestor.widget is Pressable ||
          ancestor.widget is task.VaultButton ||
          ancestor.widget is SetupCommitAction) {
        belongsToAuditedWidget = true;
        return false;
      }
      return true;
    });
    if (belongsToAuditedWidget) continue;
    final finder = find.byElementPredicate(
      (candidate) => identical(candidate, element),
    );
    if (nodeOwners.containsKey(tester.getSemantics(finder).id)) continue;
    final properties = (element.widget as Semantics).properties;
    check(
      element,
      kind: 'Explicit semantic button',
      enabled: properties.enabled ?? properties.onTap != null,
      label: properties.label,
      identifier: properties.identifier,
    );
  }
  for (final element
      in find
          .byWidgetPredicate(
            (widget) =>
                widget is Semantics &&
                (widget.properties.identifier?.startsWith('vault.screen.') ??
                    false),
          )
          .evaluate()) {
    final finder = find.byElementPredicate(
      (candidate) => identical(candidate, element),
    );
    final data = tester.getSemantics(finder).getSemanticsData();
    screens.add({
      'identifier': data.identifier,
      'button': data.flagsCollection.isButton,
      'tap': data.hasAction(SemanticsAction.tap),
    });
    if (data.flagsCollection.isButton || data.hasAction(SemanticsAction.tap)) {
      failures.add('${data.identifier}: screen inherits button/tap');
    }
  }
  // These reports contain UI copy/state only; never addresses or QR payloads.
  debugPrint(
    'BUTTON_SEMANTICS_SWEEP ${jsonEncode({'screen': screen, 'controls': facts, 'screenNodes': screens, 'skipped': skipped, 'existingIdentifierOwnerSplits': existingOwnerSplits})}',
  );
  expect(facts, isNotEmpty, reason: '$screen must mount a product control');
  expect(
    failures,
    isEmpty,
    reason: '$screen must expose each control independently',
  );
}
