import 'package:flutter/material.dart';

import '../data/review.dart';
import 'copy/app_copy.dart';
import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'vault_controller.dart';
import 'qr_camera.dart';
import 'vault_semantic_ids.dart';
import 'vault_identified_semantics.dart';

class VaultScreen extends StatefulWidget {
  const VaultScreen({
    super.key,
    required this.controller,
    this.cameraBuilder,
    this.onExit,
  });
  final VaultController controller;
  final CameraBuilder? cameraBuilder;
  final Future<void> Function()? onExit;

  @override
  State<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends State<VaultScreen> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    widget.controller.onLifecycle(state);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Widget _field(String label, String value, {bool technical = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(height: 5),
            Text(
              value,
              textDirection: TextDirection.ltr,
              style: technical
                  ? Theme.of(context).textTheme.bodyMedium
                        ?.copyWith(fontFamily: 'Geist Mono')
                  : Theme.of(context).textTheme.bodyLarge,
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      if (controller.covered) {
        return const Scaffold(
          body: Center(child: Text(ScreenCopy.reviewHidden)),
        );
      }
      final review = controller.review;
      final formattedAmount = formatZat(
        review?.external['amount_zat'] as int? ?? 0,
      );
      final unitOffset = formattedAmount.lastIndexOf(' ');
      final amountNumber = formattedAmount.substring(0, unitOffset);
      final amountUnit = formattedAmount.substring(unitOffset + 1);
      final decimalOffset = amountNumber.indexOf('.');
      final amountWhole = decimalOffset < 0
          ? amountNumber
          : amountNumber.substring(0, decimalOffset);
      final amountFraction = decimalOffset < 0
          ? ''
          : amountNumber.substring(decimalOffset + 1);
      return Semantics(
        identifier: review == null
            ? VaultSemanticIds.screenRequestScan
            : VaultSemanticIds.screenReview,
        container: true,
        child: Scaffold(
          appBar: AppBar(
            leading: widget.onExit == null
                ? null
                : VaultIdentifiedSemantics(
                    identifier: VaultSemanticIds.actionBackToPreview,
                    child: IconButton(
                      tooltip: ScreenCopy.backToPreview,
                      onPressed: widget.onExit,
                      icon: const Icon(Icons.arrow_back),
                    ),
                  ),
            title: const Text(ScreenCopy.syntheticReview),
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: HazeSizing.contentWidth,
                ),
                child: LayoutBuilder(
                  builder: (context, bounds) => ListView(
                    padding: EdgeInsets.fromLTRB(
                      HazeSpacing.pageInset(bounds.maxWidth),
                      8,
                      HazeSpacing.pageInset(bounds.maxWidth),
                      28,
                    ),
                    children: [
                      if (review == null) ...[
                        const _EvidenceNotice(),
                        const SizedBox(height: 24),
                      ],
                      if (controller.scanHandle case final handle?) ...[
                        Text(
                          ScreenCopy.scanSyntheticRequest,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const Text(ScreenCopy.syntheticAccountOnly),
                        const SizedBox(height: 12),
                        SizedBox(
                          height: 280,
                          child:
                              widget.cameraBuilder?.call(
                                handle,
                                (result) => controller.acceptCameraResult(
                                  handle,
                                  result,
                                ),
                              ) ??
                              QrCamera(
                                key: ValueKey(handle),
                                handle: handle,
                                onResult: (result) => controller
                                    .acceptCameraResult(handle, result),
                              ),
                        ),
                        Text(
                          controller.expectedFragments == 0
                              ? ScreenCopy.waitingForQrFrames
                              : ScreenCopy.receivedQrFrames(
                                  controller.uniqueFragments,
                                  controller.expectedFragments,
                                ),
                        ),
                        VaultIdentifiedSemantics(
                          identifier: VaultSemanticIds.requestCancel,
                          child: OutlinedButton(
                            onPressed: controller.cancel,
                            child: const Text(ScreenCopy.cancelScan),
                          ),
                        ),
                      ] else if (review == null) ...[
                        VaultIdentifiedSemantics(
                          identifier: VaultSemanticIds.actionStartScan,
                          child: FilledButton(
                            onPressed: controller.busy
                                ? null
                                : controller.startScan,
                            child: const Text(ScreenCopy.scanQrRequest),
                          ),
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton(
                          onPressed: controller.busy
                              ? null
                              : controller.loadRequest,
                          child: const Text(ScreenCopy.loadSyntheticRequest),
                        ),
                      ] else ...[
                        Semantics(
                          label: formattedAmount,
                          child: ExcludeSemantics(
                            child: Wrap(
                              key: const ValueKey('review-amount'),
                              crossAxisAlignment: WrapCrossAlignment.end,
                              children: [
                                Text(
                                  '$amountWhole${amountFraction.isEmpty ? '' : '.'}',
                                  key: const ValueKey('review-amount-whole'),
                                  style: Theme.of(context)
                                      .textTheme
                                      .headlineMedium
                                      ?.copyWith(
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                ),
                                Text(
                                  amountFraction,
                                  key: const ValueKey('review-amount-fraction'),
                                  style: Theme.of(context)
                                      .textTheme
                                      .headlineMedium
                                      ?.copyWith(
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  amountUnit,
                                  key: const ValueKey('review-amount-unit'),
                                  style: Theme.of(context).textTheme.titleLarge,
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          ScreenCopy.syntheticTransaction,
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                        const SizedBox(height: 16),
                        const _EvidenceNotice(),
                        const SizedBox(height: 22),
                        _field(
                          ScreenCopy.recipientLabel,
                          review.external['address'] as String,
                          technical: true,
                        ),
                        const Divider(height: 28),
                        _field(
                          ScreenCopy.fee,
                          formatZat(review.fields['fee_zat'] as int),
                        ),
                        _field(
                          ScreenCopy.change,
                          formatZat(review.change['amount_zat'] as int),
                        ),
                        _field(
                          ScreenCopy.changeAddressLabel,
                          review.change['address'] as String,
                          technical: true,
                        ),
                        _field(ScreenCopy.memo, review.memoText),
                        VaultIdentifiedSemantics(
                          identifier: VaultSemanticIds.reviewMemoExpand,
                          child: ExpansionTile(
                            title: const Text(ScreenCopy.inspectAllMemoBytes),
                            children: [
                              _field(
                                ScreenCopy.hexadecimal,
                                review.memoHex,
                                technical: true,
                              ),
                            ],
                          ),
                        ),
                        _field(
                          ScreenCopy.expiryHeight,
                          '${review.fields['expiry_height']}',
                        ),
                        _field(
                          ScreenCopy.networkAndPool,
                          '${review.fields['network']} / ${review.fields['pool']}',
                        ),
                        VaultIdentifiedSemantics(
                          identifier: VaultSemanticIds.reviewTechnicalBindings,
                          child: ExpansionTile(
                            title: const Text(ScreenCopy.technicalBindings),
                            children: [
                              _field(
                                ScreenCopy.reviewHash,
                                review.reviewHash,
                                technical: true,
                              ),
                              _field(
                                ScreenCopy.requestDigest,
                                review.requestDigest,
                                technical: true,
                              ),
                              _field(
                                ScreenCopy.effectHash,
                                review.effectHash,
                                technical: true,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: null,
                          icon: const Icon(Icons.lock_outline),
                          label: const Text(ScreenCopy.signingUnavailable),
                        ),
                        const SizedBox(height: 12),
                        VaultIdentifiedSemantics(
                          identifier: VaultSemanticIds.requestCancel,
                          child: OutlinedButton(
                            onPressed: controller.cancel,
                            child: const Text(ScreenCopy.discardRequest),
                          ),
                        ),
                      ],
                      if (controller.busy)
                        const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                      if (controller.error case final error?)
                        _field(
                          ScreenCopy.unableToContinue,
                          AppCopy.message(error),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _EvidenceNotice extends StatelessWidget {
  const _EvidenceNotice();

  @override
  Widget build(BuildContext context) => const HazeNotice(
    tone: HazeNoticeTone.info,
    icon: Icons.science_outlined,
    title: ScreenCopy.testFixtureOnly,
    body: ScreenCopy.testFixtureLimitation,
  );
}
