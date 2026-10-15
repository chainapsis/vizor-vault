import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'design_tokens.dart';
import 'app_theme.dart';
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
      trailing: IconButton(
        tooltip: controller.retirementBusy || controller.canCheckRetirement
            ? 'Close removal'
            : 'Keep wallet',
        onPressed: controller.closeRetirement,
        icon: const Icon(Icons.close),
      ),
      title: const Text('Remove wallet'),
    ),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: HazeSizing.contentWidth),
          child: ScrollAffordance(
            builder: (scroll) => ListView(
              controller: scroll,
              padding: EdgeInsets.fromLTRB(
                MediaQuery.sizeOf(context).width <= 350 ? 20 : 24,
                24,
                MediaQuery.sizeOf(context).width <= 350 ? 20 : 24,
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
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: context.groupedSurface,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: const Text(
                    'The final confirmation appears in native controls on this phone. Only this phone’s copy is removed. Any other copies are unchanged.',
                  ),
                ),
                const SizedBox(height: 28),
                FilledButton(
                  onPressed: controller.canLaunchRetirement
                      ? controller.launchRetirement
                      : null,
                  child: const Text('Review removal on this phone'),
                ),
                const SizedBox(height: 16),
                if (controller.retirementBusy) ...[
                  const LinearProgressIndicator(),
                  const SizedBox(height: 16),
                  const Text(
                    'Finish on this phone. Once removal starts, closing the screen waits for it to finish.',
                  ),
                ],
                if (controller.retirementMessage case final message?) ...[
                  const SizedBox(height: 16),
                  Semantics(liveRegion: true, child: Text(message)),
                ],
                if (controller.canCheckRetirement) ...[
                  const SizedBox(height: 16),
                  OutlinedButton(
                    onPressed: controller.checkRetirementAgain,
                    child: const Text('Check removal again'),
                  ),
                ],
                const SizedBox(height: 16),
                TextButton(
                  onPressed: controller.closeRetirement,
                  child: Text(
                    controller.retirementBusy || controller.canCheckRetirement
                        ? 'Close removal'
                        : 'Keep wallet',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
