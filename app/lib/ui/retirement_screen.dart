import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import 'app_controller.dart';
import 'action_dock.dart';
import 'haze_components.dart';
import 'slide_to_approve.dart';
import 'task_components.dart';
import 'vault_problem.dart';
import 'vault_problem_details.dart';

class RetirementScreen extends StatefulWidget {
  const RetirementScreen({
    super.key,
    required this.controller,
    required this.accountName,
  });
  final AppController controller;
  final AccountDisplayName accountName;
  @override
  State<RetirementScreen> createState() => _RetirementScreenState();
}

class _RetirementScreenState extends State<RetirementScreen> {
  int _attempt = 0;
  AppController get controller => widget.controller;

  Future<void> _approve() async {
    await controller.launchRetirement();
    if (mounted) setState(() => _attempt++);
  }

  @override
  Widget build(BuildContext context) {
    final title = controller.retirementBusy
        ? 'Removing wallet…'
        : controller.canCheckRetirement
        ? 'Check wallet removal'
        : 'Remove this wallet?';
    final description = controller.retirementBusy
        ? 'Keep this app open while this phone removes ${widget.accountName.signingLabel}.'
        : controller.canCheckRetirement
        ? 'This phone could not confirm whether the wallet was removed. Check the result before continuing.'
        : 'This phone will stop signing for ${widget.accountName.signingLabel}; your recovery words can restore it later. You’ll confirm removal on the next screen.';
    return Scaffold(
      appBar: controller.canLaunchRetirement
          ? null
          : hazeAppBar(
              context,
              title: const Text('Remove wallet'),
              trailing: controller.canLaunchRetirement
                  ? null
                  : IconButton(
                      tooltip: 'Close',
                      onPressed: controller.closeRetirement,
                      icon: const Icon(Icons.close),
                    ),
            ),
      body: SafeArea(
        child: HazePage(
          child: HazeShortStatusLayout(
            child: Column(
              key: const ValueKey('retirement-decision-content'),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(title, style: Theme.of(context).textTheme.headlineMedium),
                const SizedBox(height: 16),
                Text(description),
                if (!controller.retirementBusy) ...[
                  const SizedBox(height: 20),
                  const HazeNotice(
                    tone: HazeNoticeTone.caution,
                    title: 'Make sure you have your recovery words first.',
                  ),
                  const SizedBox(height: 12),
                  HazeSettingsRow(
                    label: 'Words may be exposed? Move your funds first',
                    onTap: controller.canOpenRecoveryGuide
                        ? () => controller.openRecoveryGuide(
                            topic: RecoveryTopic.phraseExposure,
                          )
                        : null,
                  ),
                ],
                if (controller.retirementBusy) ...[
                  const SizedBox(height: 16),
                  const LinearProgressIndicator(),
                ],
                if (controller.retirementMessage case final message?) ...[
                  const SizedBox(height: 16),
                  Semantics(
                    liveRegion: true,
                    child: message.startsWith('Removal cancelled.')
                        ? const HazeNotice(
                            tone: HazeNoticeTone.info,
                            title: 'Removal cancelled',
                            body: 'Your wallet remains on this phone.',
                          )
                        : HazeNotice(
                            tone: HazeNoticeTone.caution,
                            title: 'Removal needs attention',
                            body: message,
                          ),
                  ),
                ],
                if (controller.retirementDiagnostic case final diagnostic?)
                  VaultProblemDetails(
                    problem: VaultProblem.cleanup(
                      retirementDiagnostic: diagnostic,
                    ),
                  ),
                if (controller.canCheckRetirement)
                  HazeButton(
                    label: 'Check removal again',
                    kind: HazeButtonKind.secondary,
                    onPressed: controller.checkRetirementAgain,
                  ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: controller.canLaunchRetirement
          ? ReviewApprovalDock(
              key: const ValueKey('retirement-primary-action-dock'),
              binding: 'wallet-removal-$_attempt',
              label: 'Slide to remove',
              compactLabel: 'Remove wallet',
              cancelLabel: 'Keep wallet',
              tone: ApprovalTone.destructive,
              onCompleted: _approve,
              onCancel: controller.closeRetirement,
            )
          : HazeActionDock(
              key: const ValueKey('retirement-primary-action-dock'),
              child: HazeButton(
                label: 'Close',
                kind: HazeButtonKind.secondary,
                onPressed: controller.closeRetirement,
              ),
            ),
    );
  }
}
