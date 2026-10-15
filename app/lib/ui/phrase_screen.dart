import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'action_dock.dart';
import 'design_tokens.dart';
import 'app_theme.dart';
import 'scroll_affordance.dart';
import 'haze_components.dart';
import 'task_heading.dart';

class PhraseScreen extends StatelessWidget {
  const PhraseScreen({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final compactConsent = usesCompactConsentLayout(context);
    return Scaffold(
      appBar: hazeAppBar(
        context,
        trailing: IconButton(
          tooltip: 'Close phrase viewing',
          onPressed: controller.closePhraseView,
          icon: const Icon(Icons.close),
        ),
        title: const Text('Recovery words'),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: HazeSizing.contentWidth,
            ),
            child: ScrollAffordance(
              builder: (scroll) => ListView(
                controller: scroll,
                padding: EdgeInsets.fromLTRB(
                  MediaQuery.sizeOf(context).width <= 350 ? 20 : 24,
                  compactConsent ? 4 : 24,
                  MediaQuery.sizeOf(context).width <= 350 ? 20 : 24,
                  compactConsent ? 16 : 32,
                ),
                children: [
                  if (compactConsent)
                    Text(
                      'Your recovery words give full access to your funds. Never share them with Vizor, a support agent or anyone asking you to scan a QR.',
                      style: Theme.of(context).textTheme.bodyLarge,
                    )
                  else
                    const TaskHeading(
                      icon: Icons.key_outlined,
                      title: 'View in private',
                      description: 'Your recovery words give full access to your funds. Never share them with Vizor, a support agent or anyone asking you to scan a QR.',
                    ),
                  SizedBox(height: compactConsent ? 16 : 24),
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: context.groupedSurface,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Text(
                      compactConsent
                          ? 'View only in a private place and keep these words secret. Do not take screenshots or record the words. Screen capture protection depends on your operating system.'
                          : 'Check who can see your screen. Do not take screenshots or record the words. Screen capture protection depends on your operating system.',
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (controller.phraseBusy)
                    const Text(
                      'Finish viewing on this phone before continuing.',
                    ),
                  if (controller.phraseMessage case final String message)
                    Semantics(liveRegion: true, child: Text(message)),
                ],
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBar: HazeActionDock(
        key: const ValueKey('phrase-primary-action-dock'),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(
                compactConsent ? 'Keep these words private' : 'I am in a private place and will keep these words secret',
              ),
              value: controller.phraseAcknowledged,
              onChanged: controller.busy
                  ? null
                  : (value) => controller.acknowledgePhrase(value ?? false),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: controller.busy || !controller.phraseAcknowledged
                  ? null
                  : controller.launchPhraseView,
              child: const Text('Authenticate to view words'),
            ),
          ],
        ),
      ),
    );
  }
}
