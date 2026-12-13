import '../../../core/design/widgets/vault_identity.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';

import 'package:material_ui/material_ui.dart';

import '../native/account_client.dart';
import '../../../core/native/presentation_preferences_client.dart';
import '../../../core/wallet/signer_network_client.dart';

import '../../../app/app_controller.dart';
import 'connect_wallet_screen.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/app_messages.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/task_components.dart' show VaultQrPlate;
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/pool_badge.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/widgets/review_parts.dart' show DetailRow;
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart' as foundation;
import '../../../core/qr/widgets/qr_frame_player.dart';
import '../../../core/qr/widgets/qr_presentation_surface.dart';
import '../../../core/design/widgets/badge_note.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/warn_mark.dart';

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
    final walletName = controller.homeWalletName;
    final timed = controller.hasTimedAccountDisplay;
    // The shortest viewport where these details leave the QR its full size.
    final roomyHeight = 591 + (timed ? 40 : 0);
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
            builder: (context, room) {
              // Below it, the details tighten instead of the QR shrinking.
              final roomy = room.maxHeight >= roomyHeight;
              final rowPadding = roomy ? 8.0 : 4.0;
              return SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 4),
                child: _AccountQrContent(
                  viewportHeight: math.max(0, room.maxHeight - 12),
                  controlsHeight: QrHelpPlayback.extentFor(
                    context,
                    math.max(1, room.maxWidth - 48),
                  ),
                  qr: qr ?? const SizedBox.shrink(),
                  details: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (timed && roomy) const SizedBox(height: 8),
                      if (timed)
                        Center(
                          child: _AccountQrTimeLeft(controller: controller),
                        ),
                      SizedBox(height: timed && !roomy ? 4 : 8),
                      if (display.carriesQuantumStorage) ...[
                        const _CarriesPools(),
                        SizedBox(height: roomy ? 12 : 8),
                      ],
                      GroupCard(
                        key: const ValueKey('account-share-metadata'),
                        dividerIndent: 18,
                        children: [
                          DetailRow(
                            label: ScreenCopy.walletLabel,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            textStyle: context.type.callout,
                            valueContent: VaultIdentityValue(
                              fallbackName: walletName,
                            ),
                            verticalPadding: rowPadding,
                          ),
                          DetailRow(
                            label: ScreenCopy.networkLabel,
                            textStyle: context.type.callout,
                            value: signerNetworkState.signerNetworkLabel,
                            verticalPadding: rowPadding,
                            valueColor: kSignerNetwork == 'testnet'
                                ? context.colors.warnInk
                                : null,
                          ),
                        ],
                      ),
                      SizedBox(height: roomy ? 12 : 6),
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
              );
            },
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

/// What this account QR hands to Vizor Wallet, as the pools it carries. Shown
/// only when the QR carries Quantum storage keys.
class _CarriesPools extends StatelessWidget {
  const _CarriesPools();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget pill(Widget icon, String label) => Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          icon,
          const SizedBox(width: 6),
          Text(
            label,
            style: context.type.footnote.copyWith(
              color: c.ink,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        pill(
          const PoolIcon(shielded: true, size: 16),
          ScreenCopy.carriesShielded,
        ),
        pill(
          ExcludeSemantics(
            child: VaultIcon(
              VaultGlyph.poolQuantumSafe,
              size: 16,
              color: c.ink,
            ),
          ),
          ScreenCopy.carriesQuantumStorage,
        ),
      ],
    );
  }
}
