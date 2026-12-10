import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final viewport in [
      (size: const Size(375, 812), scale: 1.0),
      (size: const Size(320, 568), scale: 2.0),
      (size: const Size(1024, 768), scale: 2.0),
    ]) {
      testWidgets(
        '${platform.name} scanner modes share bottom actions at ${viewport.size} scale${viewport.scale}',
        (tester) async {
          await tester.binding.setSurfaceSize(viewport.size);
          addTearDown(() => tester.binding.setSurfaceSize(null));
          configureCaptureViewport(tester, (
            name: 'scanner-${platform.name}',
            size: viewport.size,
            textScale: viewport.scale,
            brightness: Brightness.light,
          ), safeArea: true);
          Rect? firstFrame;
          Rect? firstAction;
          for (final address in [false, true]) {
            final cameraKey = GlobalKey();
            final boundaryKey = GlobalKey();
            final title = address
                ? ScreenCopy.scanReceiveAddressInVizor
                : ScreenCopy.scanARequest;
            var cancellations = 0;
            var verifying = false;
            Widget page() => MaterialApp(
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: RepaintBoundary(
                key: boundaryKey,
                child: SharedScanPresentation(
                  requestViewfinder: !address,
                  addressViewfinder: address,
                  camera: SizedBox.expand(key: cameraKey),
                  title: title,
                  message: address
                      ? ScreenCopy.checkReceivingAddress
                      : ScreenCopy.scanARequest,
                  verifying: verifying,
                  progress: verifying ? .5 : null,
                  onCancel: () async => cancellations++,
                ),
              ),
            );
            await tester.pumpWidget(page());
            await tester.pump(const Duration(milliseconds: 900));
            await tester.pumpAndSettle();
            final action = vaultControl(VaultSemanticIds.requestCancel);
            final frame = find.byKey(const ValueKey('scan-viewport-square'));
            final actionRect = tester.getRect(action);
            final frameRect = tester.getRect(frame);
            if ((platform == TargetPlatform.iOS &&
                    viewport.size.width == 375) ||
                (platform == TargetPlatform.android &&
                    viewport.size.width == 320)) {
              await captureDesignSurface(
                tester,
                boundaryKey: boundaryKey,
                scenario:
                    'scanner-${platform.name}-${address ? 'address' : 'request'}',
                viewport: (
                  name:
                      '${viewport.size.width.toInt()}-${viewport.scale}-light',
                  size: viewport.size,
                  textScale: viewport.scale,
                  brightness: Brightness.light,
                ),
                primaryControls: [VaultSemanticIds.requestCancel],
                evidence: const {
                  'surface': 'production Flutter scanner with empty camera fixture; no native camera/runtime',
                },
              );
            }
            expect(
              find.descendant(
                of: action,
                matching: find.text(ScreenCopy.cancel),
              ),
              findsOneWidget,
            );
            expect(actionRect.top, greaterThan(frameRect.bottom));
            expect(
              actionRect.center.dy,
              greaterThan(viewport.size.height * .75),
            );
            expect(
              actionRect.bottom,
              lessThanOrEqualTo(viewport.size.height - 34),
            );
            expect(actionRect.width, greaterThanOrEqualTo(96));
            // Only the address scan keeps a caption above Cancel.
            expect(
              find.text(ScreenCopy.addressQrOnly).hitTestable(),
              address ? findsOneWidget : findsNothing,
            );
            if (firstFrame == null) {
              firstFrame = frameRect;
              firstAction = actionRect;
            } else {
              // The request scan has no caption, so a height-constrained
              // address frame, and the Cancel pill that matches its width,
              // may be narrower. Both stay centered on the same row.
              expect(frameRect.width, lessThanOrEqualTo(firstFrame.width));
              expect(frameRect.center.dx, closeTo(firstFrame.center.dx, .01));
              expect(actionRect.top, firstAction!.top);
              expect(actionRect.height, firstAction.height);
              expect(actionRect.width, frameRect.width);
              expect(actionRect.center.dx, closeTo(firstAction.center.dx, .01));
            }
            final camera = tester.element(find.byKey(cameraKey));
            final cameraRect = tester.getRect(find.byKey(cameraKey));
            verifying = true;
            await tester.pumpWidget(page());
            await tester.pump(const Duration(milliseconds: 300));
            expect(tester.element(find.byKey(cameraKey)), same(camera));
            expect(tester.getRect(find.byKey(cameraKey)), cameraRect);
            expect(tester.getRect(frame), frameRect);
            expect(tester.getRect(action), actionRect);
            expect(
              find.textContaining(
                address ? 'Checking address' : 'Checking request',
              ),
              findsOneWidget,
            );
            await tester.tap(action);
            await tester.pump();
            expect(cancellations, 1);
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox.shrink());
          }
        },
      );
    }
  }
}
