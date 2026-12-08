import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';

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
import '../../../core/design/widgets/task_components.dart' show VaultQrPlate;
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
  static const _preferredPlateSide = 327.0;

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
    final changeDensity = _density == 0 && offersCoarserDensity
        ? () => setState(() => _density = 1)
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
              platePadding: 16,
              showControls: frames.length > 1,
              accountPlayback: true,
              scanHelpOpen: _density > 0,
              onCoarserDensity: changeDensity,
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
              platePadding: 16,
              showControls: frames.length > 1,
              accountPlayback: true,
              scanHelpOpen: _density > 0,
              onCoarserDensity: changeDensity,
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
          body: LayoutBuilder(
            builder: (context, room) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 4),
              child: _AccountQrContent(
                viewportHeight: math.max(0, room.maxHeight - 12),
                controlsHeight: QrFramePlayer.accountControlsExtent(
                  context,
                  math.max(1, room.maxWidth - 48),
                ),
                qr: qr ?? const SizedBox.shrink(),
                details: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (controller.hasTimedAccountDisplay) ...[
                      const SizedBox(height: 8),
                      Center(child: _AccountQrTimeLeft(controller: controller)),
                    ],
                    const SizedBox(height: 8),
                    GroupCard(
                      key: const ValueKey('account-share-metadata'),
                      dividerIndent: 18,
                      children: [
                        DetailRow(
                          label: ScreenCopy.walletLabel,
                          value: walletName,
                          verticalPadding: 8,
                        ),
                        if (kSignerNetwork != 'mainnet')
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
                            label: 'Start date to pick',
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
                ),
              ),
            ),
          ),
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
  if (kSignerNetwork != 'mainnet' ||
      metadata == null ||
      metadata.origin == VaultSetupOrigin.restored) {
    return null;
  }
  if (metadata.startKind == VaultWalletStartKind.month) {
    return _setupMonth(context, metadata, chosen: true);
  }
  return metadata.origin == VaultSetupOrigin.created
      ? _setupMonth(context, metadata)
      : null;
}

/// Measures the real metadata/note first so density changes cannot move the
/// plate. A constrained viewport spends room on readable guidance and scrolls
/// the remaining content with the existing canonical compact plate size.
class _AccountQrContent extends MultiChildRenderObjectWidget {
  _AccountQrContent({
    required this.viewportHeight,
    required this.controlsHeight,
    required Widget qr,
    required Widget details,
  }) : super(children: [qr, details]);
  final double viewportHeight;
  final double controlsHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _AccountQrContentBox(viewportHeight, controlsHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    _AccountQrContentBox renderObject,
  ) {
    renderObject.viewportHeight = viewportHeight;
    renderObject.controlsHeight = controlsHeight;
  }
}

class _AccountQrParentData extends ContainerBoxParentData<RenderBox> {}

class _AccountQrContentBox extends RenderBox
    with
        ContainerRenderObjectMixin<
          RenderBox,
          ContainerBoxParentData<RenderBox>
        >,
        RenderBoxContainerDefaultsMixin<
          RenderBox,
          ContainerBoxParentData<RenderBox>
        > {
  _AccountQrContentBox(this._viewportHeight, this._controlsHeight);
  double _viewportHeight;
  double _controlsHeight;
  set controlsHeight(double value) {
    if (value == _controlsHeight) return;
    _controlsHeight = value;
    markNeedsLayout();
  }

  set viewportHeight(double value) {
    if (value == _viewportHeight) return;
    _viewportHeight = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! ContainerBoxParentData<RenderBox>) {
      child.parentData = _AccountQrParentData();
    }
  }

  @override
  void performLayout() {
    final qr = firstChild!;
    final details = lastChild!;
    final width = constraints.maxWidth;
    details.layout(BoxConstraints.tightFor(width: width), parentUsesSize: true);
    final largest = math.min(_AccountScreenState._preferredPlateSide, width);
    final smallest = math.min(VaultQrPlate.responseSide, largest);
    final side = (_viewportHeight - details.size.height - _controlsHeight)
        .clamp(smallest, largest);
    qr.layout(
      BoxConstraints.tightFor(width: width, height: side + _controlsHeight),
      parentUsesSize: true,
    );
    (qr.parentData! as ContainerBoxParentData<RenderBox>).offset = Offset.zero;
    (details.parentData! as ContainerBoxParentData<RenderBox>).offset = Offset(
      0,
      qr.size.height,
    );
    size = constraints.constrain(
      Size(width, qr.size.height + details.size.height),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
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
    final importedDate =
        metadata?.origin == VaultSetupOrigin.restored &&
        metadata?.startKind != VaultWalletStartKind.height;
    final summary = importedDate
        ? 'Pick when you first created this vault.'
        : height != null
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
            if (!importedDate) ...[
              VaultIcon(
                VaultGlyph.clock,
                size: 16,
                color: context.secondaryText,
              ),
              const SizedBox(width: 6),
            ],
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
