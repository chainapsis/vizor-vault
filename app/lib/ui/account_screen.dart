import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/presentation_preferences_service.dart';
import '../data/signer_network.dart';
import '../data/setup_metadata_service.dart';

import 'app_controller.dart';
import 'action_dock.dart';
import 'app_theme.dart';
import 'copy/app_copy.dart';
import 'copy/app_messages.dart';
import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'vault_components.dart';
import 'qr_frame_player.dart';
import 'qr_presentation_surface.dart';
import 'scroll_affordance.dart';
import 'reveal_consent.dart';
import 'task_components.dart';
import 'vault_semantic_ids.dart';
import 'vault_icon.dart';

class AccountScreen extends StatelessWidget {
  const AccountScreen({
    super.key,
    required this.controller,
    this.presentationService,
  });

  static final _platformPresentation = PlatformQrPresentationService();
  final AppController controller;
  final QrPresentationService? presentationService;

  @override
  Widget build(BuildContext context) {
    final display = controller.accountDisplay;
    final displayId = controller.accountDisplayId;
    if (display == null) {
      return RevealConsent(
        title: ScreenCopy.connectWalletApp,
        heading: ScreenCopy.connectWalletApp,
        body: _AccountConsentBody(controller: controller),
        warning: ScreenCopy.viewingAccessWarning,
        scopeLabels: [
          controller.accountDisplayName.signingLabel,
          signerNetworkState.signerNetworkLabel,
        ],
        cautionLabels: {
          if (kSignerNetwork == 'testnet')
            signerNetworkState.signerNetworkLabel,
        },
        binding: 'account-reveal',
        label: ScreenCopy.slideToShowAccountQr,
        compactLabel: ScreenCopy.showAccountQr,
        cancelLabel: ScreenCopy.closeAccountQr,
        enabled:
            !controller.busy &&
            controller.hasLockedVault &&
            controller.hasViewingContext,
        onApproved: () async {
          controller.acknowledgeAccount(true);
          await controller.revealAccount();
        },
        onCancel: controller.closeAccountReveal,
        details: const SizedBox.shrink(),
        screenSemanticsIdentifier: VaultSemanticIds.screenAccountExport,
        approvalSemanticsIdentifier: VaultSemanticIds.accountExportApprove,
        cancelSemanticsIdentifier: VaultSemanticIds.actionClose,
        detailsSemanticsIdentifier: VaultSemanticIds.reviewDetails,
      );
    }
    final scope = Text(
      '${controller.accountDisplayName.signingLabel} · ${signerNetworkState.signerNetworkLabel}',
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurface,
        fontSize: 15,
        fontWeight: FontWeight.w500,
      ),
    );
    return Semantics(
      identifier: VaultSemanticIds.screenAccountQr,
      container: true,
      child: Scaffold(
        appBar: vaultAppBar(
          context,
          title: const Text(ScreenCopy.connectWalletApp),
          trailing: VaultCloseButton(
            onPressed: controller.closeAccountReveal,
            label: ScreenCopy.closeAccountQr,
            identifier: VaultSemanticIds.actionClose,
          ),
        ),
        body: SafeArea(
          child: VaultPage(
            verticalInset: 0,
            child: LayoutBuilder(
              builder: (context, bounds) => ScrollAffordance(
                builder: (scroll) => SingleChildScrollView(
                  controller: scroll,
                  padding: const EdgeInsets.only(top: 20, bottom: 16),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: bounds.maxHeight > 36
                          ? bounds.maxHeight - 36
                          : 0,
                    ),
                    child: Align(
                      alignment: VaultQrPlate.groupAlignment,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (displayId != null)
                            QrPresentationSurface(
                              boostBrightness: false,
                              key: ObjectKey(display),
                              service:
                                  presentationService ?? _platformPresentation,
                              id: displayId,
                              onAvailable: () {
                                controller.accountPresentationShown(
                                  displayId,
                                  display,
                                );
                              },
                              preparing: QrFramePlayer(
                                key: const ValueKey('account-qr-preparing'),
                                frames: display.frames,
                                isClosed: () => display.isClosed,
                                label: ScreenCopy.accountQr,
                                preparing: true,
                                semanticsIdentifierForPosition:
                                    VaultSemanticIds.qrAccountFrame,
                                maxSide: double.infinity,
                                quietZoneInPlate: true,
                                platePadding: 20,
                                showControls: display.frameCount > 1,
                              ),
                              onUnavailable: (_) {
                                if (controller.accountDisplayId == displayId &&
                                    identical(
                                      controller.accountDisplay,
                                      display,
                                    )) {
                                  unawaited(
                                    controller.closeAccountReveal(
                                      message: AppMessage
                                          .accountQrPresentationFailed,
                                    ),
                                  );
                                }
                              },
                              child: QrFramePlayer(
                                frames: display.frames,
                                isClosed: () => display.isClosed,
                                label: ScreenCopy.accountQr,
                                maxSide: double.infinity,
                                quietZoneInPlate: true,
                                platePadding: 20,
                                showControls: display.frameCount > 1,
                                semanticsIdentifierForPosition:
                                    VaultSemanticIds.qrAccountFrame,
                              ),
                            ),
                          const SizedBox(height: 18),
                          scope,
                          const SizedBox(height: 8),
                          _WalletStartLine(metadata: controller.setupMetadata),
                          if (controller.hasTimedAccountDisplay) ...[
                            const SizedBox(height: 8),
                            Center(
                              child: _AccountQrTimeLeft(controller: controller),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        bottomNavigationBar: VaultActionDock(
          key: const ValueKey('account-primary-action-dock'),
          child: VaultButton(
            onPressed: controller.closeAccountReveal,
            label: ScreenCopy.done,
            semanticsIdentifier: VaultSemanticIds.accountExportHide,
          ),
        ),
      ),
    );
  }
}

class _AccountQrTimeLeft extends StatefulWidget {
  const _AccountQrTimeLeft({required this.controller});

  final AppController controller;

  @override
  State<_AccountQrTimeLeft> createState() => _AccountQrTimeLeftState();
}

class _AccountQrTimeLeftState extends State<_AccountQrTimeLeft>
    with WidgetsBindingObserver {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      _start();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _start();
      if (mounted) setState(() {});
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _start() {
    _timer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      QrTimeLeftPill(remaining: widget.controller.accountDisplayRemaining);
}

String? _setupMonth(BuildContext context, VaultSetupMetadata? metadata) =>
    metadata == null
    ? null
    : MaterialLocalizations.of(context)
          .formatMonthYear(DateTime.parse('${metadata.month}-01'));

String _walletStartGuidance(
  BuildContext context,
  VaultSetupMetadata? metadata,
) => switch (metadata?.origin) {
  VaultSetupOrigin.created => ScreenCopy.createdWalletStart(
    _setupMonth(context, metadata)!,
  ),
  VaultSetupOrigin.restored => ScreenCopy.restoredWalletStart(
    _setupMonth(context, metadata)!,
  ),
  null => ScreenCopy.unknownWalletStart,
};

class _AccountConsentBody extends StatelessWidget {
  const _AccountConsentBody({required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) => ScrollAffordance(
    builder: (scroll) => SingleChildScrollView(
      controller: scroll,
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          VaultSurface(
            key: const ValueKey('account-connection-facts'),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 15.5),
                  child: VaultRequestFactRow(
                    label: ScreenCopy.accountLabel,
                    value: controller.accountDisplayName.signingLabel,
                  ),
                ),
                const Divider(height: 0),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 15.5),
                  child: VaultRequestFactRow(
                    label: ScreenCopy.networkLabel,
                    value: signerNetworkState.signerNetworkLabel,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          const _ViewingAccessCapabilities(),
          const SizedBox(height: 12),
          const VaultCautionCard(text: ScreenCopy.viewingAccessWarning),
          const SizedBox(height: 12),
          VaultSurface(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: VaultDetailsRow(
              label: ScreenCopy.howToConnect,
              reviewNavigation: true,
              semanticsIdentifier: VaultSemanticIds.reviewDetails,
              child: _ConnectionGuide(metadata: controller.setupMetadata),
            ),
          ),
          if (controller.accountMessage case final message?) ...[
            const SizedBox(height: 12),
            Semantics(
              key: const ValueKey('account-reveal-status'),
              container: true,
              liveRegion: true,
              child: Text(AppCopy.message(message)),
            ),
          ],
        ],
      ),
    ),
  );
}

class _ViewingAccessCapabilities extends StatelessWidget {
  const _ViewingAccessCapabilities();

  @override
  Widget build(BuildContext context) => VaultSurface(
    padding: const EdgeInsets.fromLTRB(16, 14, 16, 5),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          ScreenCopy.viewingAccessCapabilities,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            letterSpacing: .4,
          ),
        ),
        const SizedBox(height: 4),
        const _ViewingCapability(
          icon: VaultGlyph.eye,
          title: ScreenCopy.viewingAccessPayments,
          description: ScreenCopy.viewingAccessHistory,
        ),
        const Divider(height: 0),
        const _ViewingCapability(
          icon: VaultGlyph.link,
          title: ScreenCopy.viewingAccessPublicAddresses,
          description: ScreenCopy.viewingAccessCreateAddresses,
        ),
        const Divider(height: 0),
        const _ViewingCapability(
          icon: VaultGlyph.keyOff,
          title: ScreenCopy.viewingAccessCannotSpend,
          description: ScreenCopy.viewingAccessKeysStay,
        ),
      ],
    ),
  );
}

class _ViewingCapability extends StatelessWidget {
  const _ViewingCapability({
    required this.icon,
    required this.title,
    required this.description,
  });
  final VaultGlyph icon;
  final String title, description;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 9),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: Theme.of(context).scaffoldBackgroundColor,
            shape: BoxShape.circle,
          ),
          child: VaultIcon(
            icon,
            size: 18,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontSize: 15,
                  height: 20 / 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                description,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontSize: 13,
                  height: 18 / 13,
                  color: context.secondaryText,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _ConnectionGuide extends StatelessWidget {
  const _ConnectionGuide({required this.metadata});
  final VaultSetupMetadata? metadata;

  @override
  Widget build(BuildContext context) {
    final steps = [
      ScreenCopy.connectChooseVault,
      ScreenCopy.connectScanQr,
      _walletStartGuidance(context, metadata),
      ScreenCopy.connectConfirmAccount,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < steps.length; i++) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 24,
                  height: 24,
                  decoration: const BoxDecoration(
                    color: AppColors.lightPrimary,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    '${i + 1}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      height: 1,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    steps[i],
                    style: Theme.of(context).textTheme.bodyMedium
                        ?.copyWith(fontSize: 15, height: 21 / 15),
                  ),
                ),
              ],
            ),
          ),
          if (i < steps.length - 1) const Divider(height: 0),
        ],
        const SizedBox(height: 12),
        Text(
          ScreenCopy.walletStartEarlierFootnote,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            fontSize: 13,
            height: 19 / 13,
            color: context.secondaryText,
          ),
        ),
      ],
    );
  }
}

class _WalletStartLine extends StatelessWidget {
  const _WalletStartLine({required this.metadata});
  final VaultSetupMetadata? metadata;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      VaultIcon(VaultGlyph.clock, size: 16, color: context.secondaryText),
      const SizedBox(width: 6),
      Flexible(
        child: Text(
          switch (metadata?.origin) {
            VaultSetupOrigin.created => ScreenCopy.createdWalletStartSummary(
              _setupMonth(context, metadata)!,
            ),
            VaultSetupOrigin.restored => ScreenCopy.restoredWalletStartSummary(
              _setupMonth(context, metadata)!,
            ),
            null => ScreenCopy.unknownWalletStartSummary,
          },
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            fontSize: 14,
            height: 20 / 14,
            color: context.secondaryText,
          ),
        ),
      ),
    ],
  );
}
