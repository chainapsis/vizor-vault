import 'dart:ui' show Tristate;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';

void _expectSingleButtonNode(
  WidgetTester tester, {
  required String identifier,
  required String label,
  required bool enabled,
}) {
  final byId = find.bySemanticsIdentifier(identifier);
  expect(byId, findsOneWidget, reason: 'identifier $identifier');
  final node = tester.getSemantics(byId);
  final data = node.getSemanticsData();
  expect(data.identifier, identifier, reason: '$identifier identifier');
  expect(data.label, label, reason: '$identifier label');
  expect(data.flagsCollection.isButton, isTrue, reason: '$identifier button');
  expect(
    data.hasAction(SemanticsAction.tap),
    enabled,
    reason: '$identifier tap action',
  );
  expect(
    data.flagsCollection.isEnabled,
    enabled ? Tristate.isTrue : Tristate.isFalse,
    reason: '$identifier enabled state',
  );
  final byLabel = find.bySemanticsLabel(label);
  expect(byLabel, findsOneWidget, reason: 'label $label');
  expect(
    tester.getSemantics(byLabel).id,
    node.id,
    reason: '$identifier and $label must share one semantics node',
  );
}

Widget _wrap(Widget child) => MaterialApp(
  theme: buildAppTheme(Brightness.light),
  home: Scaffold(
    body: Center(child: SizedBox(width: 360, child: child)),
  ),
);

void main() {
  for (final playing in [true, false]) {
    for (final enabled in [true, false]) {
      testWidgets(
        'QrHelpPlayback puts identifiers on button nodes (playing=$playing, enabled=$enabled)',
        (tester) async {
          final handle = tester.ensureSemantics();
          try {
            final callback = enabled ? () {} : null;
            await tester.pumpWidget(
              _wrap(
                QrHelpPlayback(
                  plate: const SizedBox.square(dimension: 200),
                  index: 0,
                  count: 3,
                  playing: playing,
                  helpOpen: true,
                  onHelp: callback,
                  onPrevious: callback,
                  onTogglePlaying: callback,
                  onNext: callback,
                ),
              ),
            );
            _expectSingleButtonNode(
              tester,
              identifier: VaultSemanticIds.qrPreviousFrame,
              label: 'Previous frame',
              enabled: enabled,
            );
            _expectSingleButtonNode(
              tester,
              identifier: playing
                  ? VaultSemanticIds.qrPause
                  : VaultSemanticIds.qrPlay,
              label: playing ? ScreenCopy.pauseQr : ScreenCopy.playQr,
              enabled: enabled,
            );
            _expectSingleButtonNode(
              tester,
              identifier: VaultSemanticIds.qrNextFrame,
              label: ScreenCopy.nextFrame,
              enabled: enabled,
            );
            for (final id in [
              VaultSemanticIds.qrPreviousFrame,
              playing ? VaultSemanticIds.qrPause : VaultSemanticIds.qrPlay,
              VaultSemanticIds.qrNextFrame,
            ]) {
              expect(
                tester.getSize(find.bySemanticsIdentifier(id)),
                const Size.square(48),
              );
            }
          } finally {
            handle.dispose();
          }
        },
      );
    }
  }

  for (final compact in [false, true]) {
    for (final playing in [true, false]) {
      for (final enabled in [true, false]) {
        testWidgets(
          'QrPlaybackControls puts identifiers on button nodes (compact=$compact, playing=$playing, enabled=$enabled)',
          (tester) async {
            final handle = tester.ensureSemantics();
            try {
              final callback = enabled ? () {} : null;
              await tester.pumpWidget(
                _wrap(
                  QrPlaybackControls(
                    part: ScreenCopy.qrPart(1, 3),
                    playing: playing,
                    compact: compact,
                    onTogglePlaying: callback,
                    onNext: callback,
                  ),
                ),
              );
              _expectSingleButtonNode(
                tester,
                identifier: playing
                    ? VaultSemanticIds.qrPause
                    : VaultSemanticIds.qrPlay,
                label: playing ? ScreenCopy.pauseQr : ScreenCopy.playQr,
                enabled: enabled,
              );
              _expectSingleButtonNode(
                tester,
                identifier: VaultSemanticIds.qrNextFrame,
                label: ScreenCopy.nextFrame,
                enabled: enabled,
              );
            } finally {
              handle.dispose();
            }
          },
        );
      }
    }
  }

  for (final playing in [true, false]) {
    for (final enabled in [true, false]) {
      testWidgets(
        'ResponseQrPresentation puts identifiers on button nodes (playing=$playing, enabled=$enabled)',
        (tester) async {
          final handle = tester.ensureSemantics();
          try {
            final callback = enabled ? () {} : null;
            await tester.pumpWidget(
              _wrap(
                ResponseQrPresentation(
                  plate: const SizedBox.square(dimension: 272),
                  side: 272,
                  index: 0,
                  count: 3,
                  playing: playing,
                  playbackLayoutCount: 3,
                  minimumControlTarget: 48,
                  onTogglePlaying: callback,
                  onNext: callback,
                ),
              ),
            );
            _expectSingleButtonNode(
              tester,
              identifier: playing
                  ? VaultSemanticIds.qrPause
                  : VaultSemanticIds.qrPlay,
              label: playing ? ScreenCopy.pauseQr : ScreenCopy.playQr,
              enabled: enabled,
            );
            if (!playing) {
              _expectSingleButtonNode(
                tester,
                identifier: VaultSemanticIds.qrNextFrame,
                label: ScreenCopy.nextFrame,
                enabled: enabled,
              );
            }
          } finally {
            handle.dispose();
          }
        },
      );
    }
  }

  testWidgets(
    'QrHelpPlayback preserves button reading order and pause-to-play transition',
    (tester) async {
      final handle = tester.ensureSemantics();
      try {
        var playing = true;
        await tester.pumpWidget(
          StatefulBuilder(
            builder: (context, setState) => _wrap(
              QrHelpPlayback(
                plate: const SizedBox.square(dimension: 200),
                index: 0,
                count: 3,
                playing: playing,
                helpOpen: true,
                onHelp: () {},
                onPrevious: () {},
                onTogglePlaying: () => setState(() => playing = !playing),
                onNext: () {},
              ),
            ),
          ),
        );
        final prevRect = tester.getRect(
          find.bySemanticsIdentifier(VaultSemanticIds.qrPreviousFrame),
        );
        final pauseRect = tester.getRect(
          find.bySemanticsIdentifier(VaultSemanticIds.qrPause),
        );
        final nextRect = tester.getRect(
          find.bySemanticsIdentifier(VaultSemanticIds.qrNextFrame),
        );
        expect(prevRect.left, lessThan(pauseRect.left));
        expect(pauseRect.left, lessThan(nextRect.left));

        await tester.tap(find.bySemanticsIdentifier(VaultSemanticIds.qrPause));
        await tester.pump();
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.qrPause),
          findsNothing,
        );
        _expectSingleButtonNode(
          tester,
          identifier: VaultSemanticIds.qrPlay,
          label: ScreenCopy.playQr,
          enabled: true,
        );
      } finally {
        handle.dispose();
      }
    },
  );
}
