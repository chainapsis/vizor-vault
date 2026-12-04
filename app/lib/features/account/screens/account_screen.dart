import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../native/account_client.dart';
import '../../../core/native/presentation_preferences_client.dart';
import '../../../core/wallet/signer_network_client.dart';
import '../../../core/wallet/setup_metadata_client.dart';

import '../../../app/app_controller.dart';
import 'connect_wallet_screen.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/app_messages.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/review_parts.dart' show DetailRow;
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart' as foundation;
import '../../../core/qr/widgets/qr_frame_player.dart';
import '../../../core/qr/widgets/qr_presentation_surface.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/badge_note.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/warn_mark.dart';
import '../../../core/design/widgets/vault_icon.dart';

class AccountScreen extends StatefulWidget {
  const AccountScreen({
    super.key,
    required this.controller,
    this.presentationService,
  });

  final AppController controller;
  final QrPresentationClient? presentationService;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  static final _platformPresentation = PlatformQrPresentationClient();
  static const _preferredPlateSide = 272.0;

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
      if (controller.accountBiometricPolicyChanged) {
        return StepScaffold(
          title: ShellCopy.notice,
          onBack: controller.closeAccountReveal,
          content: [
            Semantics(
              liveRegion: true,
              child: Note(AppCopy.message(controller.accountMessage!)),
            ),
          ],
          actions: [
            foundation.VaultButton(
              identifier: VaultSemanticIds.actionClose,
              label: ScreenCopy.close,
              onPressed: controller.accountBusy
                  ? null
                  : controller.closeAccountReveal,
            ),
          ],
        );
      }
      return ConnectWalletPage(controller: controller);
    }
    final offersCoarserDensity = display.coarserFrames.isNotEmpty;
    final frames = _density == 0
        ? display.frames
        : display.coarserFrames[_density - 1];
    final changeDensity = _density < display.coarserFrames.length
        ? () => setState(() => _density++)
        : null;
    final hidden = controller.hasPassphraseWallet;
    final walletName = hidden
        ? AppCopy.passphraseWallet
        : controller.homeWalletName;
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
              integratedPlayback: true,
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
              integratedPlayback: true,
              semanticsIdentifierForPosition: VaultSemanticIds.qrAccountFrame,
            ),
          );
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context)
          .copyWith(physics: const ClampingScrollPhysics()),
      child: Semantics(
        identifier: VaultSemanticIds.screenAccountQr,
        container: true,
        child: StepScaffold(
          showBack: false,
          handlesSystemBack: false,
          navigationTitle: ScreenCopy.vaultQrCode,
          animateContent: false,
          content: [
            ?qr,
            if (controller.hasTimedAccountDisplay) ...[
              const SizedBox(height: 8),
              Center(child: _AccountQrTimeLeft(controller: controller)),
            ],
            if (offersCoarserDensity)
              Visibility(
                visible: changeDensity != null,
                maintainState: true,
                maintainAnimation: true,
                maintainSize: true,
                child: Center(
                  child: TextButton(
                    onPressed: changeDensity,
                    child: const Text(ScreenCopy.scanNotWorking),
                  ),
                ),
              ),
            SizedBox(height: controller.hasTimedAccountDisplay ? 12 : 20),
            GroupCard(
              key: const ValueKey('account-share-metadata'),
              dividerIndent: 18,
              children: [
                DetailRow(
                  label: ScreenCopy.walletLabel,
                  value: walletName,
                  verticalPadding: 8,
                ),
                DetailRow(
                  label: ScreenCopy.networkLabel,
                  value: signerNetworkState.signerNetworkLabel,
                  verticalPadding: 8,
                  valueColor: kSignerNetwork == 'testnet'
                      ? context.colors.warnInk
                      : null,
                ),
                if (birthdate != null)
                  DetailRow(
                    key: const ValueKey('account-birthdate'),
                    label: ScreenCopy.walletStarted,
                    value: birthdate,
                    verticalPadding: 8,
                  )
                else if (!hidden)
                  Padding(
                    key: const ValueKey('account-wallet-start'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: _WalletStartLine(
                      metadata: controller.accountStartMetadata,
                      height: display.walletStartHeight,
                    ),
                  ),
              ],
            ),
            if (hidden) ...[
              const SizedBox(height: 14),
              BalancedText(
                ScreenCopy.pickWalletStartOnVizor,
                textAlign: TextAlign.center,
                style: context.type.callout.copyWith(
                  color: context.secondaryText,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Semantics(
              liveRegion: true,
              child: const BadgeNote(
                mark: WarnMark(),
                text: ScreenCopy.accountQrAccessCaution,
              ),
            ),
          ],
          actions: [
            foundation.VaultButton(
              key: const ValueKey('account-primary-action-dock'),
              label: ScreenCopy.done,
              identifier: VaultSemanticIds.accountExportHide,
              onPressed: controller.closeAccountReveal,
            ),
          ],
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
