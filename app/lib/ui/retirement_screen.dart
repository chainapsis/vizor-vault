import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'action_dock.dart';
import 'design_tokens.dart';
import 'scroll_affordance.dart';
import 'haze_components.dart';
import 'task_heading.dart';

class RetirementScreen extends StatelessWidget {
  const RetirementScreen({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: hazeAppBar(
      context,
      trailing: controller.hasUnresolvedRetirement
          ? null
          : IconButton(
              tooltip: 'Keep wallet',
              onPressed: controller.closeRetirement,
              icon: const Icon(Icons.close),
            ),
      title: const Text('Remove wallet'),
    ),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: HazeSizing.contentWidth),
          child: LayoutBuilder(
            builder: (context, bounds) => ScrollAffordance(
              builder: (scroll) => ListView(
                controller: scroll,
                padding: EdgeInsets.fromLTRB(
                  HazeSpacing.pageInset(bounds.maxWidth),
                  24,
                  HazeSpacing.pageInset(bounds.maxWidth),
                  32,
                ),
                children: [
                  const TaskHeading(
                    icon: Icons.phonelink_erase_outlined,
                    title: 'Keep access before removal',
                    description: 'Removing this wallet stops this phone from signing for it. Keep a recovery copy, or verify that your funds have moved to another wallet, before continuing.',
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'If your recovery words may be exposed, move funds to fresh recovery words first. Removing this phone’s copy does not make exposed words secret again.',
                  ),
                  const SizedBox(height: 24),
                  const HazeNotice(
                    tone: HazeNoticeTone.info,
                    title: 'The final confirmation appears in native controls on this phone',
                    body: 'Only this phone’s copy is removed. Any other copies are unchanged.',
                  ),

                  const SizedBox(height: 16),
                  if (controller.retirementBusy) ...[
                    const LinearProgressIndicator(),
                    const SizedBox(height: 16),
                    const Text(
                      'Finish in the native confirmation on this phone, then wait for the result. Leaving cannot undo a confirmed removal.',
                    ),
                  ],
                  if (controller.retirementMessage case final message?) ...[
                    const SizedBox(height: 16),
                    Semantics(liveRegion: true, child: Text(message)),
                  ],

                  if (_largeText(context) &&
                      !controller.hasUnresolvedRetirement) ...[
                    const SizedBox(height: 16),
                    _keepWallet(),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    ),
    bottomNavigationBar: HazeActionDock(
      key: const ValueKey('retirement-primary-action-dock'),
      child: _largeText(context)
          ? _primary()
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _primary(),
                if (!controller.hasUnresolvedRetirement) ...[
                  const SizedBox(height: 8),
                  _keepWallet(),
                ],
              ],
            ),
    ),
  );

  /// At large text the dock holds only the primary; Keep wallet scrolls.
  static bool _largeText(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(14) >= 21;

  Widget _primary() => FilledButton(
    onPressed: controller.canCheckRetirement
        ? controller.checkRetirementAgain
        : controller.canLaunchRetirement
        ? controller.launchRetirement
        : null,
    child: Text(
      controller.retirementBusy
          ? 'Checking removal status'
          : controller.canCheckRetirement
          ? 'Check removal again'
          : controller.hasUnresolvedRetirement
          ? 'Removal status unconfirmed'
          : 'Review removal on this phone',
    ),
  );

  Widget _keepWallet() => TextButton(
    onPressed: controller.closeRetirement,
    child: const Text('Keep wallet'),
  );
}
