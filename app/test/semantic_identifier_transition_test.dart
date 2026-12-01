import 'dart:ui' show Tristate;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/copy/shell_copy.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/accessibility/vault_identified_semantics.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_icon_finders.dart';

void main() {
  testWidgets(
    'prepare confirmation to create replaces each semantic role node',
    (tester) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(const _ProtectionRoleHarness());

        final checkNode = tester.getSemantics(
          find.bySemanticsIdentifier(VaultSemanticIds.setupCheckProtection),
        );
        final checkAction = tester.getSemantics(
          find.bySemanticsLabel(ScreenCopy.continueAction),
        );
        expect(
          checkAction.getSemanticsData().hasAction(SemanticsAction.tap),
          isTrue,
        );
        expect(
          checkAction.getSemanticsData().flagsCollection.isEnabled,
          Tristate.isTrue,
        );

        await tester.tap(find.bySemanticsLabel(ScreenCopy.continueAction));
        await tester.pump();

        final confirmationFinder = find.bySemanticsIdentifier(
          VaultSemanticIds.setupConfirmOffline,
        );
        final confirmationNode = tester.getSemantics(confirmationFinder);
        final confirmationAction = tester.getSemantics(
          find.bySemanticsLabel(ScreenCopy.offlineAcknowledgement),
        );
        expect(confirmationNode.id, isNot(checkNode.id));
        expect(
          tester.binding.rootPipelineOwner.semanticsOwner!.getSemanticsNode(
            checkNode.id,
          ),
          isNull,
        );
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.setupCheckProtection),
          findsNothing,
        );
        expect(
          confirmationAction.getSemanticsData().hasAction(SemanticsAction.tap),
          isTrue,
        );

        await tester.tap(
          find.bySemanticsLabel(ScreenCopy.offlineAcknowledgement),
        );
        await tester.pump();

        final createFinder = find.bySemanticsIdentifier(
          VaultSemanticIds.setupCreate,
        );
        final createNode = tester.getSemantics(createFinder);
        final createAction = tester.getSemantics(
          find.bySemanticsLabel(ShellCopy.createWallet),
        );
        expect(createNode.id, isNot(confirmationNode.id));
        expect(
          tester.binding.rootPipelineOwner.semanticsOwner!.getSemanticsNode(
            confirmationNode.id,
          ),
          isNull,
        );
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.setupConfirmOffline),
          findsNothing,
        );
        expect(createNode.identifier, VaultSemanticIds.setupCreate);
        expect(
          createAction.getSemanticsData().hasAction(SemanticsAction.tap),
          isTrue,
        );
        expect(
          createAction.getSemanticsData().flagsCollection.isEnabled,
          Tristate.isTrue,
        );

        await tester.tap(find.bySemanticsLabel(ShellCopy.createWallet));
        await tester.pump();

        expect(find.text('Actions 3'), findsOneWidget);
        expect(tester.getSemantics(createFinder).id, createNode.id);
      } finally {
        handle.dispose();
      }
    },
  );

  testWidgets('pause to play replaces the semantic role node', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      await tester.pumpWidget(const _QrRoleHarness());

      final pauseNode = tester.getSemantics(
        find.bySemanticsIdentifier(VaultSemanticIds.qrPause),
      );
      final pauseAction = tester.getSemantics(
        find.bySemanticsLabel(ScreenCopy.pauseQr),
      );
      expect(
        pauseAction.getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
      );

      await tester.tap(find.bySemanticsLabel(ScreenCopy.pauseQr));
      await tester.pump();

      final playNode = tester.getSemantics(
        find.bySemanticsIdentifier(VaultSemanticIds.qrPlay),
      );
      final playAction = tester.getSemantics(
        find.bySemanticsLabel(ScreenCopy.playQr),
      );
      expect(playNode.id, isNot(pauseNode.id));
      expect(
        tester.binding.rootPipelineOwner.semanticsOwner!.getSemanticsNode(
          pauseNode.id,
        ),
        isNull,
      );
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.qrPause),
        findsNothing,
      );
      expect(playNode.identifier, VaultSemanticIds.qrPlay);
      expect(
        playAction.getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
      );
    } finally {
      handle.dispose();
    }
  });

  testWidgets('same role retains its semantic node and child state', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    try {
      await tester.pumpWidget(const _StableRoleHarness());

      final roleFinder = find.bySemanticsIdentifier(
        VaultSemanticIds.actionContinue,
      );
      final initialRoleNode = tester.getSemantics(roleFinder);

      await tester.tap(find.byKey(const ValueKey('stateful-action')));
      await tester.pump();
      expect(find.text('Count 1'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('rebuild-same-role')));
      await tester.pump();
      expect(tester.getSemantics(roleFinder).id, initialRoleNode.id);
      expect(find.text('Count 1'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('toggle-enabled')));
      await tester.pump();
      expect(tester.getSemantics(roleFinder).id, initialRoleNode.id);
      expect(find.text('Count 1'), findsOneWidget);
      final disabledAction = tester.getSemantics(
        find.bySemanticsLabel('Count 1'),
      );
      expect(
        disabledAction.getSemanticsData().hasAction(SemanticsAction.tap),
        isFalse,
      );
      expect(
        disabledAction.getSemanticsData().flagsCollection.isEnabled,
        Tristate.isFalse,
      );
    } finally {
      handle.dispose();
    }
  });

  testWidgets('null identifier leaves the child unwrapped', (tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: VaultIdentifiedSemantics(
          identifier: null,
          child: SizedBox(key: ValueKey('plain-child')),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('plain-child')), findsOneWidget);
    expect(find.byType(Semantics), findsNothing);
  });
}

class _ProtectionRoleHarness extends StatefulWidget {
  const _ProtectionRoleHarness();

  @override
  State<_ProtectionRoleHarness> createState() => _ProtectionRoleHarnessState();
}

class _ProtectionRoleHarnessState extends State<_ProtectionRoleHarness> {
  var step = 0;
  var actions = 0;

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          VaultButton(
            label: switch (step) {
              0 => ScreenCopy.continueAction,
              1 => ScreenCopy.offlineAcknowledgement,
              _ => ShellCopy.createWallet,
            },
            semanticsIdentifier: switch (step) {
              0 => VaultSemanticIds.setupCheckProtection,
              1 => VaultSemanticIds.setupConfirmOffline,
              _ => VaultSemanticIds.setupCreate,
            },
            onPressed: () => setState(() {
              actions += 1;
              if (step < 2) step += 1;
            }),
          ),
          Text('Actions $actions'),
        ],
      ),
    ),
  );
}

class _QrRoleHarness extends StatefulWidget {
  const _QrRoleHarness();

  @override
  State<_QrRoleHarness> createState() => _QrRoleHarnessState();
}

class _QrRoleHarnessState extends State<_QrRoleHarness> {
  var playing = true;

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      body: VaultIdentifiedSemantics(
        identifier: playing
            ? VaultSemanticIds.qrPause
            : VaultSemanticIds.qrPlay,
        child: TextButton.icon(
          key: const ValueKey('qr-frame-play-pause'),
          onPressed: () => setState(() => playing = !playing),
          icon: VaultIcon(playing ? VaultGlyph.pause : VaultGlyph.play),
          label: Text(
            playing ? ScreenCopy.pause : ScreenCopy.play,
            semanticsLabel: playing ? ScreenCopy.pauseQr : ScreenCopy.playQr,
          ),
        ),
      ),
    ),
  );
}

class _StableRoleHarness extends StatefulWidget {
  const _StableRoleHarness();

  @override
  State<_StableRoleHarness> createState() => _StableRoleHarnessState();
}

class _StableRoleHarnessState extends State<_StableRoleHarness> {
  var enabled = true;
  var revision = 0;

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          VaultIdentifiedSemantics(
            identifier: VaultSemanticIds.actionContinue,
            child: _StatefulCounterButton(enabled: enabled),
          ),
          TextButton(
            key: const ValueKey('rebuild-same-role'),
            onPressed: () => setState(() => revision += 1),
            child: Text('Rebuild $revision'),
          ),
          TextButton(
            key: const ValueKey('toggle-enabled'),
            onPressed: () => setState(() => enabled = !enabled),
            child: const Text('Toggle enabled'),
          ),
        ],
      ),
    ),
  );
}

class _StatefulCounterButton extends StatefulWidget {
  const _StatefulCounterButton({required this.enabled});

  final bool enabled;

  @override
  State<_StatefulCounterButton> createState() => _StatefulCounterButtonState();
}

class _StatefulCounterButtonState extends State<_StatefulCounterButton> {
  var count = 0;

  @override
  Widget build(BuildContext context) => FilledButton(
    key: const ValueKey('stateful-action'),
    onPressed: widget.enabled ? () => setState(() => count += 1) : null,
    child: Text('Count $count'),
  );
}
