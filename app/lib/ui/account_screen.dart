import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/account_service.dart';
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
import 'design_tokens.dart';
import 'vault_components.dart';
import 'qr_frame_player.dart';
import 'qr_presentation_surface.dart';
import 'scroll_affordance.dart';
import 'setup_components.dart';
import 'how_it_works_screen.dart' show SetupPhoneIcon;
import 'task_components.dart';
import 'vault_semantic_ids.dart';
import 'vault_identified_semantics.dart';
import 'vault_icon.dart';

class AccountScreen extends StatefulWidget {
  const AccountScreen({
    super.key,
    required this.controller,
    this.presentationService,
  });

  final AppController controller;
  final QrPresentationService? presentationService;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  static final _platformPresentation = PlatformQrPresentationService();
  static const _preferredPlateSide = 313.0;

  AppController get controller => widget.controller;
  AccountDisplay? _currentDisplay;
  int _density = 0;

  @override
  Widget build(BuildContext context) {
    final display = controller.accountDisplay;
    final displayId = controller.accountDisplayId;
    if (!identical(_currentDisplay, display)) {
      _currentDisplay = display;
      _density = 0;
    }
    if (display == null) {
      return Semantics(
        identifier: VaultSemanticIds.screenAccountExport,
        container: true,
        child: SetupPage(
          title: ScreenCopy.connectVizorWallet,
          trailing: VaultCloseButton(
            onPressed: controller.closeAccountReveal,
            label: ScreenCopy.closeAccountQr,
            identifier: VaultSemanticIds.actionClose,
          ),
          action: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (controller.accountMessage case final message?) ...[
                Semantics(
                  key: const ValueKey('account-reveal-status'),
                  liveRegion: true,
                  child: Text(
                    AppCopy.message(message),
                    style: setupBodyStyle(context),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              SetupButton(
                label: ScreenCopy.readyShowMyQr,
                identifier: VaultSemanticIds.accountExportApprove,
                onPressed:
                    !controller.busy &&
                        controller.hasLockedVault &&
                        controller.hasViewingContext
                    ? () async {
                        controller.acknowledgeAccount(true);
                        await controller.revealAccount();
                      }
                    : null,
              ),
            ],
          ),
          child: _ConnectSteps(controller: controller),
        ),
      );
    }
    final offersCoarserDensity = display.coarserFrames.isNotEmpty;
    final frames = _density == 0
        ? display.frames
        : display.coarserFrames[_density - 1];
    final scope = Text.rich(
      TextSpan(
        children: [
          TextSpan(text: '${controller.accountDisplayName.signingLabel} · '),
          TextSpan(
            text: signerNetworkState.signerNetworkLabel,
            style: TextStyle(
              color: kSignerNetwork == 'testnet' ? context.warningMark : null,
            ),
          ),
        ],
      ),
      textAlign: TextAlign.center,
      style: setupHeadingStyle(context),
    );
    final birthdate = controller.hasPassphraseWallet
        ? null
        : _birthdateMonth(context, controller.accountStartMetadata);
    final qr = displayId == null
        ? null
        : QrPresentationSurface(
            boostBrightness: false,
            key: ObjectKey(display),
            service: widget.presentationService ?? _platformPresentation,
            id: displayId,
            onAvailable: () {
              controller.accountPresentationShown(displayId, display);
            },
            preparing: QrFramePlayer(
              key: ValueKey(('account-qr-preparing', _density)),
              frames: frames,
              isClosed: () => display.isClosed,
              label: ScreenCopy.accountQr,
              preparing: true,
              semanticsIdentifierForPosition: VaultSemanticIds.qrAccountFrame,
              maxSide: _preferredPlateSide,
              quietZoneInPlate: true,
              platePadding: 20,
              showControls: frames.length > 1,
            ),
            onUnavailable: (_) {
              if (controller.accountDisplayId == displayId &&
                  identical(controller.accountDisplay, display)) {
                unawaited(
                  controller.closeAccountReveal(
                    message: AppMessage.accountQrPresentationFailed,
                  ),
                );
              }
            },
            child: QrFramePlayer(
              key: ValueKey(_density),
              frames: frames,
              isClosed: () => display.isClosed,
              label: ScreenCopy.accountQr,
              maxSide: _preferredPlateSide,
              quietZoneInPlate: true,
              platePadding: 20,
              showControls: frames.length > 1,
              semanticsIdentifierForPosition: VaultSemanticIds.qrAccountFrame,
            ),
          );
    return Semantics(
      identifier: VaultSemanticIds.screenAccountQr,
      container: true,
      child: Scaffold(
        appBar: vaultAppBar(
          context,
          title: const Text(ScreenCopy.vaultQrCode),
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
              builder: (context, viewport) {
                final padding = EdgeInsets.only(
                  top: offersCoarserDensity ? VaultSpacing.md : 42,
                  bottom: VaultSpacing.xs,
                );
                // Fit the plate in the space left by the real controls and
                // metadata at regular sizes. Short or enlarged layouts scroll.
                final fitBody =
                    offersCoarserDensity &&
                    viewport.maxWidth >= 320 &&
                    viewport.maxHeight >= 560 &&
                    MediaQuery.textScalerOf(context).scale(16) <= 16;
                final content = Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (qr != null) Flexible(flex: fitBody ? 1 : 0, child: qr),
                    if (controller.hasTimedAccountDisplay) ...[
                      const SizedBox(height: 8),
                      Center(child: _AccountQrTimeLeft(controller: controller)),
                    ],
                    if (displayId != null &&
                        _density < display.coarserFrames.length)
                      Center(
                        child: TextButton(
                          onPressed: () => setState(() => _density++),
                          child: const Text(ScreenCopy.scanNotWorking),
                        ),
                      ),
                    SizedBox(
                      height: offersCoarserDensity ? VaultSpacing.sm : 62,
                    ),
                    scope,
                    const SizedBox(height: 9),
                    if (birthdate != null)
                      Text(
                        ScreenCopy.birthdateMonth(birthdate),
                        key: const ValueKey('account-birthdate'),
                        textAlign: TextAlign.center,
                        style: setupBodyStyle(
                          context,
                          secondary: true,
                          weight: FontWeight.w500,
                        ),
                      )
                    else
                      KeyedSubtree(
                        key: const ValueKey('account-wallet-start'),
                        child: _WalletStartLine(
                          metadata: controller.accountStartMetadata,
                          height: display.walletStartHeight,
                        ),
                      ),
                    SizedBox(
                      height: offersCoarserDensity ? VaultSpacing.sm : 49,
                    ),
                    Center(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: offersCoarserDensity
                              ? _preferredPlateSide
                              : 252,
                        ),
                        child: Text(
                          ScreenCopy.accountQrAccessCaution,
                          textAlign: TextAlign.center,
                          style: setupBodyStyle(
                            context,
                            weight: FontWeight.w500,
                          ).copyWith(color: context.plumForeground),
                        ),
                      ),
                    ),
                  ],
                );
                return ScrollAffordance(
                  builder: (scroll) => SingleChildScrollView(
                    controller: scroll,
                    padding: padding,
                    child: ConstrainedBox(
                      constraints: fitBody
                          ? BoxConstraints(
                              maxHeight: viewport.maxHeight - padding.vertical,
                            )
                          : const BoxConstraints(),
                      child: content,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        bottomNavigationBar: VaultActionDock(
          key: const ValueKey('account-primary-action-dock'),
          child: SetupButton(
            onPressed: controller.closeAccountReveal,
            label: ScreenCopy.done,
            identifier: VaultSemanticIds.accountExportHide,
          ),
        ),
      ),
    );
  }
}

String? _birthdateMonth(BuildContext context, VaultSetupMetadata? metadata) {
  if (kSignerNetwork != 'mainnet' || metadata == null) return null;
  if (metadata.startKind == VaultWalletStartKind.month) {
    return _setupMonth(context, metadata, chosen: true);
  }
  return metadata.origin == VaultSetupOrigin.created
      ? _setupMonth(context, metadata)
      : null;
}

class _ConnectSteps extends StatelessWidget {
  const _ConnectSteps({required this.controller});
  final AppController controller;
  @override
  Widget build(BuildContext context) {
    final month = controller.hasPassphraseWallet
        ? null
        : _birthdateMonth(context, controller.setupMetadata);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const VaultCautionCard(text: ScreenCopy.viewingAccessWarning),
        const SizedBox(height: 24),
        const _ConnectStep(
          title: ScreenCopy.connectStepWalletOne,
          online: true,
          lines: [
            ScreenCopy.goToImportWallet,
            ScreenCopy.thenSelectConnectVault,
          ],
        ),
        _ConnectStep(
          title: ScreenCopy.connectStepVault,
          online: false,
          scope:
              '${controller.accountDisplayName.signingLabel} · ${signerNetworkState.signerNetworkLabel}',
          lines: const [
            ScreenCopy.revealConnectQr,
            ScreenCopy.tapButtonOnThisPhone,
            ScreenCopy.scanWithVizor,
            ScreenCopy.pointWalletCamera,
          ],
        ),
        _ConnectStep(
          title: ScreenCopy.connectStepWalletThree,
          online: true,
          last: true,
          lines: [
            if (month != null) ScreenCopy.setBirthdate(month),
            ScreenCopy.importWalletFromVault,
          ],
        ),
        MergeSemantics(
          child: VaultIdentifiedSemantics(
            identifier: VaultSemanticIds.reviewDetails,
            child: TextButton(
              onPressed: () => showVaultDetailsSheet<void>(
                context,
                title: ScreenCopy.details,
                child: _AccountConsentBody(controller: controller),
              ),
              child: const Text(ScreenCopy.details),
            ),
          ),
        ),
      ],
    );
  }
}

class _ConnectStep extends StatelessWidget {
  const _ConnectStep({
    required this.title,
    required this.online,
    required this.lines,
    this.scope,
    this.last = false,
  });
  final String title;
  final bool online, last;
  final List<String> lines;
  final String? scope;
  @override
  Widget build(BuildContext context) => Stack(
    children: [
      if (!last)
        Positioned(
          left: 18,
          top: 60,
          bottom: 16,
          width: 1.5,
          child: ColoredBox(color: Theme.of(context).dividerColor),
        ),
      Padding(
        padding: EdgeInsets.only(bottom: last ? 0 : 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                SetupPhoneIcon(online: online, size: 40),
                const SizedBox(width: 8),
                Expanded(child: Text(title, style: setupHeadingStyle(context))),
              ],
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.only(left: 48),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (scope != null) ...[
                    Text(
                      scope!,
                      key: const ValueKey('connect-scope'),
                      style: setupBodyStyle(context, weight: FontWeight.w500),
                    ),
                    const SizedBox(height: 12),
                  ],
                  for (var i = 0; i < lines.length; i++) ...[
                    if (i > 0) SizedBox(height: i.isEven ? 20 : 4),
                    Text(
                      lines[i],
                      style: setupBodyStyle(
                        context,
                        secondary: i.isOdd && !last,
                        weight: i.isEven ? FontWeight.w500 : FontWeight.w400,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    ],
  );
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

String? _setupMonth(
  BuildContext context,
  VaultSetupMetadata? metadata, {
  bool chosen = false,
}) {
  final month = chosen ? metadata?.chosenMonth : metadata?.month;
  return month == null
      ? null
      : MaterialLocalizations.of(context)
            .formatMonthYear(DateTime.parse('$month-01'));
}

String _walletStartGuidance(
  BuildContext context,
  VaultSetupMetadata? metadata,
) {
  final month = _setupMonth(context, metadata);
  if (month == null) return ScreenCopy.unknownWalletStart;
  return switch (metadata?.origin) {
    VaultSetupOrigin.created => ScreenCopy.createdWalletStart(month),
    VaultSetupOrigin.restored => ScreenCopy.restoredWalletStart(month),
    null => ScreenCopy.unknownWalletStart,
  };
}

class _AccountConsentBody extends StatelessWidget {
  const _AccountConsentBody({required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) => Padding(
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
            semanticsIdentifier: VaultSemanticIds.accountExportHowToConnect,
            child: _ConnectionGuide(
              hintEligible:
                  kSignerNetwork == 'mainnet' &&
                  !controller.hasPassphraseWallet,
              metadata: controller.hasPassphraseWallet
                  ? null
                  : controller.setupMetadata,
              metadataKnown:
                  controller.hasPassphraseWallet ||
                  controller.setupMetadataKnown,
            ),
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
  const _ConnectionGuide({
    required this.metadata,
    required this.metadataKnown,
    required this.hintEligible,
  });
  final VaultSetupMetadata? metadata;
  final bool metadataKnown;
  final bool hintEligible;

  @override
  Widget build(BuildContext context) {
    final steps = [
      ScreenCopy.connectChooseVault,
      ScreenCopy.connectScanQr,
      ScreenCopy.connectConfirmAccount,
      hintEligible &&
              (metadata?.effectiveHeight != null ||
                  (!metadataKnown && metadata == null))
          ? ScreenCopy.connectCheckWalletStart
          : _walletStartGuidance(context, metadata),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < steps.length; i++) ...[
          if (i < 3) _ConnectionPhoneGroup(thisPhone: i == 1),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.onSurface,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    '${i + 1}',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.surface,
                      fontSize: 12,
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
                        ?.copyWith(fontSize: 15, height: 22 / 15),
                  ),
                ),
              ],
            ),
          ),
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

class _ConnectionPhoneGroup extends StatelessWidget {
  const _ConnectionPhoneGroup({required this.thisPhone});
  final bool thisPhone;
  @override
  Widget build(BuildContext context) {
    final label = thisPhone
        ? ScreenCopy.connectThisPhone
        : ScreenCopy.connectOtherPhone;
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 14, 0, 2),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: thisPhone
                  ? Theme.of(context).colorScheme.onSurface
                  : Theme.of(context).colorScheme.surface,
              border: thisPhone
                  ? null
                  : Border.all(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? AppColors.darkControlOutline
                          : AppColors.connectionPhoneOutline,
                      width: 1.5,
                    ),
            ),
            child: VaultIcon(
              thisPhone ? VaultGlyph.lock : VaultGlyph.wifi,
              size: 16,
              color: thisPhone
                  ? Theme.of(context).colorScheme.surface
                  : Theme.of(context).colorScheme.onSurface,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Semantics(
              label: label,
              child: ExcludeSemantics(
                child: Text(
                  label.toUpperCase(),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    letterSpacing: .7,
                    color: context.secondaryText,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _WalletStartLine extends StatelessWidget {
  const _WalletStartLine({required this.metadata, required this.height});
  final VaultSetupMetadata? metadata;
  final int? height;

  @override
  Widget build(BuildContext context) {
    final selectedMonth = _setupMonth(
      context,
      metadata,
      chosen: metadata?.startKind == VaultWalletStartKind.month,
    );
    final month = height != null
        ? selectedMonth
        : _setupMonth(context, metadata);
    final summary = height != null
        ? month != null &&
                  (metadata?.origin == VaultSetupOrigin.created ||
                      metadata?.startKind == VaultWalletStartKind.month)
              ? ScreenCopy.createdWalletStartSummary(month)
              : ScreenCopy.walletStartHeightSummary(height!)
        : switch (metadata?.origin) {
            VaultSetupOrigin.created when month != null =>
              ScreenCopy.createdWalletStartSummary(month),
            VaultSetupOrigin.restored when month != null =>
              ScreenCopy.restoredWalletStartSummary(month),
            _ => ScreenCopy.unknownWalletStartSummary,
          };
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            VaultIcon(VaultGlyph.clock, size: 16, color: context.secondaryText),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                summary,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontSize: 16,
                  height: 22 / 16,
                  color: context.secondaryText,
                ),
              ),
            ),
          ],
        ),
        if (height != null &&
            month != null &&
            (metadata?.origin == VaultSetupOrigin.created ||
                metadata?.startKind == VaultWalletStartKind.month)) ...[
          const SizedBox(height: 4),
          Text(
            ScreenCopy.sharedWalletStartHeight(height!),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              fontSize: 16,
              height: 22 / 16,
              color: context.secondaryText,
            ),
          ),
        ],
      ],
    );
  }
}
