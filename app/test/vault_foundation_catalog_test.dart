import 'dart:ui' show SemanticsAction;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/badge_note.dart';
import 'package:vizor_vault/core/design/widgets/faded_scroll.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/widgets/note.dart';
import 'package:vizor_vault/core/design/motion/phase_slide.dart';
import 'package:vizor_vault/core/design/widgets/pressable.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/settings_widgets.dart';
import 'package:vizor_vault/core/design/motion/shaker.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_confirm.dart';
import 'package:vizor_vault/core/design/widgets/step_progress.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/motion/swap.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_text_field.dart';
import 'package:vizor_vault/core/design/motion/vault_motion.dart';

import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);

  testWidgets('foundation button exposes one name and one action', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      var count = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: VaultButton(label: 'Continue', onPressed: () => count++),
          ),
        ),
      );
      final node = tester.getSemantics(find.byType(Pressable));
      expect(node.label, 'Continue');
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      await tester.tap(find.text('Continue'));
      expect(count, 1);
    } finally {
      semantics.dispose();
    }
  });

  final viewports = remainingScreenViewports.where(
    (v) => !v.name.startsWith('375'),
  );
  for (final viewport in viewports) {
    testWidgets('foundation catalog ${viewport.name}', (tester) async {
      configureCaptureViewport(tester, viewport);
      final boundary = GlobalKey();
      final controller = TextEditingController(text: 'Public fixture');
      addTearDown(controller.dispose);
      var activated = 0;
      void action() => activated++;

      Future<void> display(String scenario, Widget page) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(viewport.brightness),
            home: RepaintBoundary(
              key: boundary,
              child: KeyedSubtree(key: ValueKey(scenario), child: page),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 600));
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'foundation-$scenario',
          viewport: viewport,
          primaryControls: const [],
        );
      }

      await display(
        'checks',
        StepScaffold(
          title: 'Readiness check',
          subtitle: 'Public component fixtures',
          centered: true,
          onBack: action,
          hero: const ResultBadge(tone: ResultTone.ok),
          progress: const StepPosition(index: 1, count: 3),
          content: [
            const SectionLabel('Vault checks'),
            const GroupCard(
              children: [
                StatusRow(label: 'Key protection', state: CheckState.ok),
                StatusRow(label: 'Bluetooth', state: CheckState.warn),
                StatusRow(label: 'Network', state: CheckState.pending),
              ],
            ),
            GroupCard(
              children: [
                ConfirmRow(
                  label: 'Airplane mode',
                  checked: true,
                  onChanged: (_) => action(),
                ),
                const ConfirmRow(
                  label: 'Pen and paper',
                  checked: false,
                  onChanged: null,
                ),
              ],
            ),
          ],
          actions: [VaultButton(label: 'Continue', onPressed: action)],
        ),
      );
      final press = await tester.startGesture(
        tester.getCenter(find.text('Continue')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'foundation-pressed',
        viewport: viewport,
        primaryControls: const ['Continue'],
      );
      await press.cancel();
      expect(activated, 0);
      await display(
        'settings',
        StepScaffold(
          title: 'Settings',
          close: true,
          onClose: action,
          grouped: true,
          content: [
            SettingsSection(
              label: 'Wallets',
              children: [
                SettingsRow(
                  title: 'Name',
                  icon: VaultIcons.settings,
                  onTap: action,
                ),
                const SettingsRow(
                  title: 'Change PIN',
                  icon: VaultIcons.lock,
                  enabled: false,
                ),
                SettingsSwitchRow(
                  icon: VaultIcons.experimental,
                  title: 'Experimental',
                  value: true,
                  onChanged: (_) => action(),
                ),
                SettingsCheckRow(
                  title: 'System',
                  selected: true,
                  onTap: action,
                ),
              ],
            ),
            const Note('Readability sample', tone: NoteTone.warn),
          ],
          actions: [
            VaultButton.secondary(label: 'Done', onPressed: action),
            const VaultButton.plain(label: 'Close', onPressed: null),
          ],
        ),
      );
      await display(
        'field',
        StepScaffold(
          title: 'Name and picture',
          body: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                Shaker(
                  trigger: 1,
                  child: VaultTextField(
                    controller: controller,
                    label: 'Wallet name',
                    error: true,
                  ),
                ),
                const SizedBox(height: 16),
                const Swap(
                  child: BadgeNote(
                    icon: VaultIcons.warnLine,
                    text: 'Public validation fixture',
                  ),
                ),
                const SizedBox(height: 16),
                PhaseSlide(
                  phase: 1,
                  child: FadedScroll(
                    height: 56,
                    itemCount: 9,
                    itemBuilder: (_, index) =>
                        Icon(index == 1 ? VaultIcons.wallet : VaultIcons.lock),
                  ),
                ),
              ],
            ),
          ),
          actions: const [VaultButton(label: 'Save', onPressed: null)],
        ),
      );
      await display(
        'review',
        ReviewScaffold(
          title: 'Review payment',
          hero: const AmountHero(
            amount: '0.001',
            chip: KindChip(label: 'Payment', icon: VaultIcons.arrowForward),
          ),
          content: [
            Section(
              label: 'Details',
              children: [
                const DetailRow(label: 'Network fee', value: '0.0001 ZEC'),
                const AddressBlock('Public address fixture'),
                NavRow(title: 'Recipient', tag: 'Shielded', onTap: action),
                DetailsLink(label: 'Transaction details', onPressed: action),
              ],
            ),
          ],
          onClose: action,
          approvalBinding: 'public-fixture',
          approvalLabel: 'Slide to sign',
          onApproved: action,
        ),
      );
      await tester.tap(find.byType(SlideToConfirm));
      expect(activated, 0);
    });
  }

  for (final reduced in [false, true]) {
    testWidgets('cut and stagger capture, reduced=$reduced', (tester) async {
      final viewport = remainingScreenViewports.firstWhere(
        (v) => v.name == '393-light',
      );
      configureCaptureViewport(tester, viewport);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reduced);
      final page = ValueNotifier(false);
      addTearDown(page.dispose);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(
            viewport.brightness,
            platform: TargetPlatform.iOS,
          ),
          home: RepaintBoundary(
            key: boundary,
            child: ValueListenableBuilder(
              valueListenable: page,
              builder: (_, second, _) {
                void back() => page.value = false;
                return PopScope(
                  canPop: false,
                  onPopInvokedWithResult: (didPop, _) {
                    if (!didPop && second) back();
                  },
                  child: VaultIosEdgeBack(
                    enabled: second,
                    onBack: back,
                    child: VaultPageTransition(
                      identity: second,
                      child: Scaffold(
                        appBar: AppBar(
                          title: VaultEntryRegion(
                            index: 0,
                            child: Text(second ? 'Review' : 'Home'),
                          ),
                        ),
                        body: VaultEntryRegion(
                          index: 1,
                          child: Center(
                            child: Text(
                              second
                                  ? 'Public review fixture'
                                  : 'Public Home fixture',
                            ),
                          ),
                        ),
                        bottomNavigationBar: VaultEntryRegion(
                          index: 2,
                          child: VaultButton(
                            label: second ? 'Close' : 'Continue',
                            onPressed: second ? back : () => page.value = true,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      Future<void> sequence(String action) async {
        await tester.pump();
        var previous = 0;
        for (final ms in [0, 16, 32, 48, 64, 80, 96, 112, 160, 240, 360, 520]) {
          await tester.pump(Duration(milliseconds: ms - previous));
          previous = ms;
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario:
                'foundation-motion-$action-${reduced ? 'reduced' : 'standard'}-${ms.toString().padLeft(3, '0')}ms',
            viewport: viewport,
            primaryControls: const [],
          );
        }
        await tester.pumpAndSettle();
      }

      await tester.tap(find.text('Continue'));
      await sequence('push');
      await tester.flingFrom(const Offset(5, 250), const Offset(200, 0), 1200);
      await sequence('edge');
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Close'));
      await sequence('close');
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await sequence('back');
      expect(page.value, isFalse);
    });
  }
}
