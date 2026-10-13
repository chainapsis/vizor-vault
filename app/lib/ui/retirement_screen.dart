import 'package:flutter/material.dart';

import 'app_controller.dart';

class RetirementScreen extends StatelessWidget {
  const RetirementScreen({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        tooltip: 'Keep wallet',
        onPressed: controller.closeRetirement,
        icon: const Icon(Icons.close),
      ),
      title: const Text('Remove wallet'),
    ),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
            children: [
              Text(
                'Keep access before removal',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 16),
              const Text(
                'Removing this wallet stops this phone from signing for it. Keep a recovery copy, or verify that your funds have moved to another wallet, before continuing.',
              ),
              const SizedBox(height: 16),
              const Text(
                'If your recovery words may be exposed, move funds to fresh recovery words first. Removing this phone’s copy does not make exposed words secret again.',
              ),
              const SizedBox(height: 24),
              const Text(
                'The final confirmation appears in native controls on this phone. Only this phone’s copy is removed. Any other copies are unchanged.',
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
                child: const Text('Keep wallet'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
