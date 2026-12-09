import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';

import 'hidden_vault_notice_test.dart' show mountSettings;
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

const _capture = String.fromEnvironment('VAULT_HIDDEN_TRANSITION_CAPTURE');

double alpha(WidgetTester tester, Finder target) {
  var result = 1.0;
  tester.element(target).visitAncestorElements((element) {
    if (element.widget case Opacity(opacity: final value)) {
      result *= value;
    }
    if (element.widget case FadeTransition(opacity: final value)) {
      result *= value.value;
    }
    return true;
  });
  return result;
}

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      '${platform.name} Settings stays painted and scrolled through hidden context changes',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        tester.view
          ..physicalSize = const Size(375, 812)
          ..devicePixelRatio = 1;
        addTearDown(() {
          tester.view.reset();
          debugDefaultTargetPlatformOverride = null;
        });
        final boundary = GlobalKey();
        final rig = await mountSettings(
          tester,
          captureKey: boundary,
          readyProfile: true,
        );
        final target = vaultControl(VaultSemanticIds.passphraseEntry);
        await Scrollable.ensureVisible(tester.element(target), alignment: .5);
        await tester.pumpAndSettle();
        final scroll = tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: find.bySemanticsIdentifier(
                      VaultSemanticIds.screenSettings,
                    ),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        final offset = scroll.pixels;
        final profileBounds = tester.getRect(
          vaultControl(VaultSemanticIds.settingsName),
        );
        // Develop sizes the card from its visible content and 56pt avatar,
        // without reserving the unavailable-image message's second line.
        expect(profileBounds.height, 56 + 18 * 2);
        final title = tester.getRect(find.text('Public vault'));
        final detail = tester.getRect(find.text('Name and picture'));
        expect(
          (title.top + detail.bottom) / 2,
          closeTo(profileBounds.center.dy, .01),
        );

        Future<void> frames(String phase, {bool hidden = false}) async {
          final pictures = <ui.Image>[];
          double? previousOpacity;
          for (var ms = 0; ms <= 224; ms += 16) {
            await tester.pump(Duration(milliseconds: ms == 0 ? 0 : 16));
            expect(
              alpha(tester, find.text('Settings').first),
              1,
              reason: '$phase at $ms ms',
            );
            expect(
              alpha(tester, vaultControl(VaultSemanticIds.settingsName)),
              1,
            );
            expect(scroll.pixels, offset);
            expect(
              tester.getRect(vaultControl(VaultSemanticIds.settingsName)),
              profileBounds,
            );
            if (hidden) expect(find.text('Close hidden vault'), findsOneWidget);
            final opacity = alpha(tester, find.text('Show secret passphrase'));
            if (phase == 'closing') {
              expect(opacity, closeTo(.4, .001));
            } else if (phase == 'base-adopted') {
              expect(opacity, greaterThanOrEqualTo(previousOpacity ?? .4));
              if (ms == 16) expect(opacity, lessThan(1));
              previousOpacity = opacity;
            }
            if (_capture.isNotEmpty) {
              await tester.runAsync(() async {
                final render =
                    boundary.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary;
                final image = await render.toImage(pixelRatio: 1);
                final bytes = (await image.toByteData(
                  format: ui.ImageByteFormat.png,
                ))!;
                final file = File('$_capture/${platform.name}-$phase-$ms.png');
                await file.parent.create(recursive: true);
                await file.writeAsBytes(bytes.buffer.asUint8List());
                pictures.add(image);
              });
            }
            expect(tester.takeException(), isNull);
          }
          if (pictures.isNotEmpty) {
            await tester.runAsync(() async {
              final recorder = ui.PictureRecorder();
              final canvas = Canvas(recorder)
                ..drawColor(Colors.white, BlendMode.src);
              for (var i = 0; i < pictures.length; i++) {
                final x = (i % 5) * 150.0, y = (i ~/ 5) * 350.0;
                final label = TextPainter(
                  textDirection: TextDirection.ltr,
                  text: TextSpan(
                    text: '${i * 16} ms',
                    style: const TextStyle(
                      color: Colors.black,
                      fontSize: 16,
                      fontFamily: 'Geist',
                    ),
                  ),
                )..layout();
                label.paint(canvas, Offset(x + 5, y + 3));
                label.dispose();
                canvas.drawImageRect(
                  pictures[i],
                  const Rect.fromLTWH(0, 0, 375, 812),
                  Rect.fromLTWH(x, y + 24, 150, 324.8),
                  Paint(),
                );
                pictures[i].dispose();
              }
              final picture = recorder.endRecording();
              final strip = await picture.toImage(750, 1050);
              picture.dispose();
              final bytes = (await strip.toByteData(
                format: ui.ImageByteFormat.png,
              ))!;
              await File('$_capture/${platform.name}-$phase-strip.png')
                  .writeAsBytes(bytes.buffer.asUint8List());
              strip.dispose();
            });
          }
        }

        final opening = rig.app.openPassphraseWallet();
        await opening;
        await tester.pump();
        await frames('opened');
        expect(rig.app.hasPassphraseWallet, isTrue);
        final close = Completer<void>();
        rig.passphrase.onClose = () async {
          await close.future;
          rig.passphrase.selected = WalletContextKind.base;
        };
        final closing = rig.app.closePassphraseWallet();
        await tester.pump();
        await frames('closing', hidden: true);
        close.complete();
        await closing;
        await tester.pump();
        await frames('base-adopted');
        expect(rig.app.hasPassphraseWallet, isFalse);
        expect(alpha(tester, find.text('Show secret passphrase')), 1);
        expect(find.text('Close hidden vault'), findsNothing);
      },
    );
  }
}
