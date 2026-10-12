import 'dart:async';

import 'package:flutter/material.dart';

import '../data/review.dart';
import 'seal_controller.dart';

class SealScreen extends StatefulWidget {
  const SealScreen({super.key, required this.controller});
  final SealController controller;

  @override
  State<SealScreen> createState() => _SealScreenState();
}

class _SealScreenState extends State<SealScreen> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      widget.controller.resume();
    } else {
      unawaited(widget.controller.cancel(background: true));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Widget _field(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 4),
        Text(value, textDirection: TextDirection.ltr),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      if (controller.covered) {
        return const Scaffold(body: Center(child: Text('Review hidden')));
      }
      final review = controller.review;
      return Scaffold(
        appBar: AppBar(title: const Text('Seal')),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  const Icon(Icons.radio_button_unchecked, size: 48),
                  const SizedBox(height: 16),
                  Text(
                    'Your signature, kept apart',
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Mobile foundation · Synthetic data only\nVault creation, recovery and signing are unavailable.',
                  ),
                  const SizedBox(height: 24),
                  OutlinedButton(
                    onPressed: controller.busy ? null : controller.probe,
                    child: const Text('Inspect native capabilities'),
                  ),
                  if (controller.capabilities case final capabilities?) ...[
                    _field('Platform', '${capabilities['platform']}'),
                    _field('Probe status', '${capabilities['status']}'),
                    const Text('Not verified on a physical device.'),
                    for (final detail
                        in (capabilities['details'] as List? ?? []))
                      _field('Observation', '$detail'),
                    for (final profile
                        in (capabilities['profiles'] as List? ?? []))
                      _field(
                        '${profile['id']}',
                        '${profile['status']}\n${profile['reason'] ?? ''}',
                      ),
                  ],
                  const SizedBox(height: 16),
                  if (review == null)
                    FilledButton(
                      onPressed: controller.busy
                          ? null
                          : controller.loadRequest,
                      child: const Text('Load synthetic signing request'),
                    )
                  else ...[
                    Text(
                      'Review synthetic transaction',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    _field(
                      'Network / pool',
                      '${review.fields['network']} / ${review.fields['pool']}',
                    ),
                    _field('Recipient', review.external['address'] as String),
                    _field(
                      'Amount',
                      formatZat(review.external['amount_zat'] as int),
                    ),
                    _field('Fee', formatZat(review.fields['fee_zat'] as int)),
                    _field(
                      'Change',
                      formatZat(review.change['amount_zat'] as int),
                    ),
                    _field(
                      'Change address',
                      review.change['address'] as String,
                    ),
                    _field('Memo', review.memoText),
                    ExpansionTile(
                      title: const Text('Inspect all 512 memo bytes'),
                      children: [_field('Hexadecimal', review.memoHex)],
                    ),
                    _field(
                      'Expiry height',
                      '${review.fields['expiry_height']}',
                    ),
                    _field('Review hash', review.reviewHash),
                    _field('Request digest', review.requestDigest),
                    _field('Effect hash', review.effectHash),
                    OutlinedButton(
                      onPressed: controller.cancel,
                      child: const Text('Discard request'),
                    ),
                  ],
                  if (controller.busy)
                    const Padding(
                      padding: EdgeInsets.all(16),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                  if (controller.error case final error?)
                    _field('Unable to continue', error),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
