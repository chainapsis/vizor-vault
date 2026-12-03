import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/scroll_affordance.dart';
import '../../../core/design/widgets/step_scaffold.dart' show Dock;
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/widgets/vault_sheet.dart' show VaultSheetContents;

/// Request permission and retry states retain the scanner's fullscreen owner.
class ScanPermissionPage extends StatelessWidget {
  const ScanPermissionPage({
    super.key,
    required this.title,
    required this.message,
    required this.onClose,
    required this.closeLabel,
    required this.closeIdentifier,
    this.denied = false,
    this.action,
  });

  final String title, message, closeLabel, closeIdentifier;
  final VoidCallback? onClose;
  final bool denied;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Theme(
    data: buildAppTheme(Brightness.dark, platform: Theme.of(context).platform),
    child: Builder(
      builder: (context) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          body: SafeArea(
            bottom: action == null,
            child: VaultSheetContents(
              title: title,
              closeLabel: closeLabel,
              closeIdentifier: closeIdentifier,
              onClose: onClose,
              constrainBody: true,
              child: Column(
                children: [
                  Expanded(
                    child: ScrollAffordance(
                      fadeColor: Theme.of(context).scaffoldBackgroundColor,
                      builder: (scroll) => SingleChildScrollView(
                        controller: scroll,
                        padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
                        child: Column(
                          children: [
                            ExcludeSemantics(
                              child: Container(
                                key: const ValueKey('scan-permission-mark'),
                                width: 56,
                                height: 56,
                                decoration: BoxDecoration(
                                  color: context.colors.surface,
                                  shape: BoxShape.circle,
                                ),
                                child: VaultIcon(
                                  VaultGlyph.qrScan,
                                  size: 28,
                                  color: context.colors.inkSecondary,
                                ),
                              ),
                            ),
                            const SizedBox(height: 20),
                            BalancedText(
                              denied
                                  ? ScreenCopy.allowCameraToScan
                                  : ScreenCopy.cameraAccessNeeded,
                              textAlign: TextAlign.center,
                              style: context.type.title2,
                            ),
                            const SizedBox(height: 12),
                            Semantics(
                              liveRegion: true,
                              child: BalancedText(
                                denied
                                    ? ScreenCopy.cameraSettingsGuidance
                                    : message,
                                textAlign: TextAlign.center,
                                style: context.type.callout.copyWith(
                                  color: context.colors.inkSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (action case final action?) Dock(children: [action]),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
