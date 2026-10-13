import 'package:flutter/material.dart';

import 'app_controller.dart';

class PhraseScreen extends StatelessWidget {
  const PhraseScreen({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        tooltip: 'Close phrase viewing',
        onPressed: controller.closePhraseView,
        icon: const Icon(Icons.close),
      ),
      title: const Text('Recovery words'),
    ),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
            children: [
              const Icon(Icons.key_outlined, size: 44),
              const SizedBox(height: 28),
              Text(
                'View in private',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 16),
              const Text(
                'Your recovery words give full access to your funds. Never share them with Vizor, a support agent or anyone asking you to scan a QR.',
              ),
              const SizedBox(height: 16),
              const Text(
                'Check who can see your screen. Do not take screenshots or record the words. Screen capture protection depends on your operating system.',
              ),
              const SizedBox(height: 24),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text(
                  'I am in a private place and will keep these words secret',
                ),
                value: controller.phraseAcknowledged,
                onChanged: controller.busy
                    ? null
                    : (value) => controller.acknowledgePhrase(value ?? false),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: controller.busy || !controller.phraseAcknowledged
                    ? null
                    : controller.launchPhraseView,
                child: const Text('Authenticate to view words'),
              ),
              const SizedBox(height: 16),
              if (controller.phraseBusy)
                const Text('Finish viewing on this phone before continuing.'),
              if (controller.phraseMessage case final String message)
                Semantics(liveRegion: true, child: Text(message)),
            ],
          ),
        ),
      ),
    ),
  );
}
