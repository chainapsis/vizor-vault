import 'dart:async';

import 'package:flutter/material.dart';

import '../data/presentation_preferences_service.dart';
import '../data/signer_network.dart';
import '../data/setup_metadata_service.dart';

import 'app_controller.dart';
import 'action_dock.dart';
import 'app_theme.dart';
import 'copy/app_copy.dart';
import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'haze_components.dart';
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
        heading: ScreenCopy.shareViewingAccess,
        accountFacts: HazeSurface(
          child: Column(
            children: [
              HazeRequestFactRow(
                label: ScreenCopy.accountLabel,
                value: controller.accountDisplayName.signingLabel,
              ),
              const Divider(height: 24),
              HazeRequestFactRow(
                label: ScreenCopy.networkLabel,
                value: signerNetworkState.signerNetworkLabel,
              ),
            ],
          ),
        ),
        description: ScreenCopy.viewingAccessDescription,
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
        details: const Text(ScreenCopy.viewingAccessDetails),
        status: controller.accountMessage == null
            ? null
            : Semantics(
                key: const ValueKey('account-reveal-status'),
                container: true,
                liveRegion: true,
                child: Text(AppCopy.message(controller.accountMessage!)),
              ),
        screenSemanticsIdentifier: VaultSemanticIds.screenAccountExport,
        approvalSemanticsIdentifier: VaultSemanticIds.accountExportApprove,
        cancelSemanticsIdentifier: VaultSemanticIds.actionClose,
        detailsSemanticsIdentifier: VaultSemanticIds.reviewDetails,
      );
    }
    final scope = Text(
      '${controller.accountDisplayName.signingLabel} · ${signerNetworkState.signerNetworkLabel}',
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.bodyMedium
          ?.copyWith(color: context.secondaryText),
    );
    return Semantics(
      identifier: VaultSemanticIds.screenAccountQr,
      container: true,
      child: Scaffold(
        appBar: hazeAppBar(
          context,
          title: const Text(ScreenCopy.connectWalletApp),
          trailing: HazeCloseButton(
            onPressed: controller.closeAccountReveal,
            label: ScreenCopy.closeAccountQr,
            identifier: VaultSemanticIds.actionClose,
          ),
        ),
        body: SafeArea(
          child: HazePage(
            child: LayoutBuilder(
              builder: (context, bodyBounds) => ScrollAffordance(
                fadeEnabled: false,
                builder: (scroll) => SingleChildScrollView(
                  controller: scroll,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: bodyBounds.maxHeight,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          ScreenCopy.accountQrScanInstruction,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 24),
                        Center(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: bodyBounds.maxHeight
                                  .clamp(0.0, 300.0)
                                  .toDouble(),
                            ),
                            child: displayId == null
                                ? const SizedBox.shrink()
                                : QrPresentationSurface(
                                    key: ObjectKey(display),
                                    service:
                                        presentationService ??
                                        _platformPresentation,
                                    id: displayId,
                                    preparing: QrFramePlayer(
                                      key: const ValueKey(
                                        'account-qr-preparing',
                                      ),
                                      frames: display.frames,
                                      isClosed: () => display.isClosed,
                                      label: ScreenCopy.accountQr,
                                      preparing: true,
                                      semanticsIdentifierForPosition:
                                          VaultSemanticIds.qrAccountFrame,
                                      maxSide: 300,
                                      quietZoneInPlate: true,
                                      showControls: display.frameCount > 1,
                                    ),
                                    onUnavailable: (_) {
                                      if (controller.accountDisplayId ==
                                              displayId &&
                                          identical(
                                            controller.accountDisplay,
                                            display,
                                          )) {
                                        unawaited(
                                          controller.closeAccountReveal(),
                                        );
                                      }
                                    },
                                    child: QrFramePlayer(
                                      frames: display.frames,
                                      isClosed: () => display.isClosed,
                                      label: ScreenCopy.accountQr,
                                      maxSide: 300,
                                      quietZoneInPlate: true,
                                      showControls: display.frameCount > 1,
                                      semanticsIdentifierForPosition:
                                          VaultSemanticIds.qrAccountFrame,
                                    ),
                                  ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        scope,
                        if (controller.hasTimedAccountDisplay) ...[
                          const SizedBox(height: 8),
                          Center(
                            child: _AccountQrTimeLeft(controller: controller),
                          ),
                        ],
                        const SizedBox(height: 20),
                        _AccountAside(
                          icon: VaultGlyph.info,
                          text: _birthdayGuidance(controller.setupMetadata),
                        ),
                        const SizedBox(height: 12),
                        const HazeSurface(
                          padding: EdgeInsets.symmetric(horizontal: 16),
                          child: HazeDetailsRow(
                            label: ScreenCopy.details,
                            reviewNavigation: true,
                            child: Text(ScreenCopy.accountQrDetails),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        bottomNavigationBar: HazeActionDock(
          key: const ValueKey('account-primary-action-dock'),
          child: HazeButton(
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

String _birthdayGuidance(VaultSetupMetadata? metadata) =>
    switch (metadata?.origin) {
      VaultSetupOrigin.created => ScreenCopy.createdWalletBirthday(
        metadata!.month,
      ),
      VaultSetupOrigin.restored => ScreenCopy.restoredWalletBirthday(
        metadata!.month,
      ),
      null => ScreenCopy.unknownWalletBirthday,
    };

class _AccountAside extends StatelessWidget {
  const _AccountAside({required this.icon, required this.text});
  final VaultGlyph icon;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      VaultIcon(icon, size: 16, color: context.secondaryText),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          text,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: context.secondaryText),
        ),
      ),
    ],
  );
}
