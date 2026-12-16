import 'dart:async';

import '../../../core/design/widgets/vault_identity.dart';

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';

import '../native/account_client.dart';
import '../../../core/native/presentation_preferences_client.dart';
import '../../../app/app_controller.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/app_messages.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/haptics.dart';
import '../../../core/design/widgets/pool_badge.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/review_parts.dart' show AddressBlock;
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/edge_fade.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_result.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/design/widgets/task_components.dart' show VaultQrPlate;
import '../../../core/qr/widgets/qr_frame_player.dart';
import '../../../core/qr/widgets/qr_presentation_surface.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../widgets/quantum_safe_seal.dart';

part 'receive_address_switch.dart';
part 'receive_address_layout.dart';

const _compactPlate = 200.0;

class ReceiveAddressScreen extends StatefulWidget {
  const ReceiveAddressScreen({
    super.key,
    required this.controller,
    this.presentationService,
  });

  final AppController controller;
  final QrPresentationClient? presentationService;

  @override
  State<ReceiveAddressScreen> createState() => _ReceiveAddressScreenState();
}

class _ReceiveAddressScreenState extends State<ReceiveAddressScreen> {
  static final _platformPresentation = PlatformQrPresentationClient();
  // The 16/16pt scroll padding and the 8pt + 48pt Rotate row. At larger text
  // the plate retains its existing compact 200pt limit. The Quantum-Safe
  // switch adds its 48pt row and 12pt gap. The Quantum-Safe view has no
  // Rotate row but keeps its space, so both views share one plate size and
  // switching does not move the address.
  static const _scrollPadding = EdgeInsets.fromLTRB(24, 16, 24, 16);
  static const _switchGap = 12.0;
  double get _switchHeight =>
      controller.quantumSafeReceiveAvailable ? 48 + _switchGap : 0;
  double get _nonAddressBodyHeight =>
      _scrollPadding.vertical + _switchHeight + 8 + 48;
  AppController get controller => widget.controller;
  int _turns = 0;
  final _bodyKey = GlobalKey();
  final _addressTextKey = GlobalKey();
  Size? _concealedSize;
  double? _concealedTextHeight;
  bool _rotating = false;
  String? _availableDisplayId;
  // The Quantum-Safe display whose seal has finished opening.
  String? _openedDisplayId;

  @override
  void didUpdateWidget(covariant ReceiveAddressScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, controller)) {
      _concealedSize = null;
      _concealedTextHeight = null;
      _rotating = false;
      _turns = 0;
      _availableDisplayId = null;
      _openedDisplayId = null;
    }
  }

  void _rememberBodySize() {
    final box = _bodyKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize && box.attached) _concealedSize = box.size;
    final text =
        _addressTextKey.currentContext?.findRenderObject() as RenderBox?;
    if (text != null && text.hasSize && text.attached) {
      _concealedTextHeight = text.size.height;
    }
  }

  Future<void> _rotate() async {
    if (_rotating) return;
    final owner = controller;
    final before = owner.accountDisplay?.receiveAddress;
    _rememberBodySize();
    setState(() {
      _rotating = true;
    });
    Haptics.tap();
    try {
      await owner.rotateReceiveAddress();
    } finally {
      if (mounted && identical(owner, controller)) {
        final after = owner.accountDisplay?.receiveAddress;
        setState(() {
          _rotating = false;
          if (before != null && after != null && before != after) _turns++;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => VaultTaskFrame(
    backgroundColor: context.colors.canvas,
    // Keep the compact plate visible between the header and the action dock.
    minimum: Size(
      _compactPlate,
      VaultTaskMinimum.barAndDock +
          _scrollPadding.top +
          _switchHeight +
          _compactPlate,
    ),
    child: _buildPage(),
  );

  Widget _buildPage() {
    // A controller-driven close (including system Back) clears private pixels
    // immediately. Retain only their layout size during the exact cleanup wait.
    _rememberBodySize();
    final display = controller.accountDisplay;
    if (display == null && !controller.accountBusy) _concealedSize = null;
    final id = controller.accountDisplayId;
    final wallet = controller.homeWalletName;
    final blocked = controller.homeConnectionBlocked;
    final message = controller.accountMessage;
    final showRetry = display == null && _concealedSize == null && !blocked;
    final done = VaultButton(
      label: ScreenCopy.done,
      onPressed: controller.closeAccountReveal,
    );

    if (display == null && message != null && !controller.accountBusy) {
      return Semantics(
        identifier: VaultSemanticIds.screenReceiveAddress,
        container: true,
        liveRegion: true,
        child: VaultResult(
          variant: VaultResultVariant.closeOnly,
          handlesSystemBack: false,
          title: ScreenCopy.addressCannotBeShown,
          detail: AppCopy.message(message),
          primaryAction: VaultResultAction(
            label: ScreenCopy.close,
            onPressed: controller.closeAccountReveal,
            identifier: VaultSemanticIds.actionPageClose,
          ),
        ),
      );
    }

    return Semantics(
      identifier: VaultSemanticIds.screenReceiveAddress,
      container: true,
      child: StepScaffold(
        close: true,
        closeIdentifier: VaultSemanticIds.actionClose,
        onClose: controller.closeAccountReveal,
        handlesSystemBack: false,
        centered: true,
        animateContent: false,
        navigationTitle: ScreenCopy.myAddress,
        trailing: HeaderIconButton(
          glyph: VaultGlyph.qrScan,
          semanticLabel: ScreenCopy.checkAnAddress,
          identifier: VaultSemanticIds.homeCheckReceiveAddress,
          onPressed: blocked || controller.busy || _rotating
              ? null
              : controller.checkFromReceiveAddress,
        ),
        body: LayoutBuilder(
          builder: (context, bounds) => EdgeFade(
            topExtent: 12,
            bottom: true,
            child: SingleChildScrollView(
              padding: _scrollPadding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (controller.quantumSafeReceiveAvailable) ...[
                    _AddressKindSwitch(
                      quantumSafe: controller.receiveQuantumSafe,
                      onChanged: blocked || controller.busy
                          ? null
                          : (quantumSafe) => unawaited(
                              controller.selectReceiveAddress(
                                quantumSafe: quantumSafe,
                              ),
                            ),
                    ),
                    const SizedBox(height: _switchGap),
                  ],
                  _KindSwitchTransition(
                    quantumSafe: controller.receiveQuantumSafe,
                    // The view being left shows only its geometry: closing
                    // conceals its address at once.
                    concealed: (quantumSafe) => _addressBody(
                      context,
                      null,
                      wallet,
                      opacity: 0,
                      availableHeight: bounds.maxHeight - _nonAddressBodyHeight,
                      kind: quantumSafe,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (id != null &&
                            display != null &&
                            display.quantumSafe ==
                                controller.receiveQuantumSafe)
                          KeyedSubtree(
                            key: _bodyKey,
                            child: QrPresentationSurface(
                              key: ObjectKey(display),
                              service:
                                  widget.presentationService ??
                                  _platformPresentation,
                              id: id,
                              boostBrightness: false,
                              // Reserve the exact incoming layout without exposing private
                              // pixels, semantics or controls before native presentation.
                              preparing: ExcludeSemantics(
                                child: IgnorePointer(
                                  child: TickerMode(
                                    enabled: false,
                                    child: _addressBody(
                                      context,
                                      display,
                                      wallet,
                                      opacity: 0,
                                      availableHeight:
                                          bounds.maxHeight -
                                          _nonAddressBodyHeight,
                                    ),
                                  ),
                                ),
                              ),
                              onUnavailable: (_) {
                                if (controller.accountDisplayId == id) {
                                  unawaited(
                                    controller.closeAccountReveal(
                                      returnHome: false,
                                      message: AppMessage
                                          .accountQrPresentationFailed,
                                    ),
                                  );
                                }
                              },
                              onAvailable: () {
                                if (mounted &&
                                    controller.accountDisplayId == id) {
                                  setState(() => _availableDisplayId = id);
                                }
                              },
                              child: TweenAnimationBuilder<double>(
                                tween: Tween(begin: 0, end: 1),
                                duration: VaultMotion.reduced(context)
                                    ? VaultMotion.quick
                                    : VaultMotion.entrance,
                                curve: VaultMotion.easeOut,
                                builder: (_, opacity, _) => _addressBody(
                                  context,
                                  display,
                                  wallet,
                                  opacity: opacity,
                                  availableHeight:
                                      bounds.maxHeight - _nonAddressBodyHeight,
                                ),
                              ),
                            ),
                          )
                        else if (controller.receiveQuantumSafe &&
                            message == null &&
                            !blocked)
                          _addressBody(
                            context,
                            null,
                            wallet,
                            opacity: 0,
                            availableHeight:
                                bounds.maxHeight - _nonAddressBodyHeight,
                          )
                        else if (message != null)
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              AppCopy.message(message),
                              textAlign: TextAlign.center,
                            ),
                          )
                        else if (controller.accountBusy &&
                            _concealedSize != null)
                          // Keep only public surfaces and geometry after retirement.
                          _addressBody(
                            context,
                            null,
                            wallet,
                            opacity: 0,
                            availableHeight:
                                bounds.maxHeight - _nonAddressBodyHeight,
                          )
                        else if (controller.accountBusy && !showRetry)
                          const Center(child: Text('Preparing address…')),
                        if (!controller.receiveQuantumSafe &&
                            (display != null || _concealedSize != null)) ...[
                          const SizedBox(height: 8),
                          Visibility(
                            visible: display != null || _rotating,
                            maintainSize: true,
                            maintainState: true,
                            maintainAnimation: true,
                            child: _RotateAddressButton(
                              turns: _turns,
                              busy:
                                  _rotating ||
                                  (id != null && _availableDisplayId != id),
                              onPressed:
                                  blocked ||
                                      controller.busy ||
                                      _availableDisplayId != id
                                  ? null
                                  : _rotate,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          if (showRetry && !controller.receiveQuantumSafe)
            VaultButton.secondary(
              label: ScreenCopy.showMyAddress,
              onPressed: controller.busy ? null : controller.revealAccount,
            ),
          done,
        ],
      ),
    );
  }

  Widget _addressBody(
    BuildContext context,
    AccountDisplay? display,
    String wallet, {
    required double opacity,
    required double availableHeight,
    bool? kind,
  }) {
    // A concealed body keeps the geometry of the selected view.
    final quantumSafe =
        display?.quantumSafe ?? kind ?? controller.receiveQuantumSafe;
    return _ReceiveAddressLayout(
      availableHeight: availableHeight,
      maxSide:
          MediaQuery.sizeOf(context).width >= 375 &&
              MediaQuery.textScalerOf(context).scale(16) <= 16
          ? _largePlate
          : _compactPlate,
      qr: quantumSafe
          ? _sealedQr(display, opacity)
          : display != null
          ? _qr(display, opacity)
          : const VaultQrPlate(
              size: _largePlate,
              padding: 12,
              child: SizedBox.expand(),
            ),
      details: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (quantumSafe)
                VaultIcon(
                  VaultGlyph.poolQuantumSafe,
                  size: 18,
                  color: context.secondaryText,
                )
              else
                const PoolIcon(shielded: true),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  quantumSafe
                      ? ScreenCopy.quantumSafeReceiveWallet(wallet)
                      : ScreenCopy.shieldedReceiveWallet(wallet),
                  textAlign: TextAlign.center,
                  style: context.type.callout.copyWith(
                    color: context.secondaryText,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (VaultIdentityScope.maybeOf(context)?.shortId case final id?)
            Center(child: VaultShortId(value: id)),
          const SizedBox(height: 24),
          GroupCard(
            dividerIndent: 16,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: display == null
                    ? quantumSafe && _concealedTextHeight == null
                          // Same height as the address it stands in for.
                          ? const ExcludeSemantics(
                              child: Opacity(
                                opacity: 0,
                                child: AddressBlock(_sealedAddressPlaceholder),
                              ),
                            )
                          : SizedBox(height: _concealedTextHeight)
                    : Semantics(
                        identifier: VaultSemanticIds.receiveAddressValue,
                        label: display.receiveAddress,
                        excludeSemantics: true,
                        child: KeyedSubtree(
                          key: _addressTextKey,
                          child: quantumSafe
                              ? AnimatedOpacity(
                                  opacity:
                                      _openedDisplayId ==
                                          controller.accountDisplayId
                                      ? opacity
                                      : 0,
                                  duration: VaultMotion.reduced(context)
                                      ? Duration.zero
                                      : VaultMotion.entrance,
                                  curve: VaultMotion.easeOut,
                                  child: AddressBlock(display.receiveAddress!),
                                )
                              : Opacity(
                                  opacity: opacity,
                                  child: AddressBlock(display.receiveAddress!),
                                ),
                        ),
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static const _largePlate = 312.0;
  static const _sealedAddressPlaceholder =
      'tutest1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq';

  // The Quantum-Safe plate stays sealed until its display is adopted, then the
  // seal opens over it. Before a display exists the seal asks for one.
  Widget _sealedQr(AccountDisplay? display, double opacity) {
    final id = display == null ? null : controller.accountDisplayId;
    final opened = id != null && _openedDisplayId == id;
    final seal = QuantumSafeSeal(
      label: ScreenCopy.quantumSafeSealHint,
      semanticLabel: ScreenCopy.showQuantumSafeAddress,
      identifier: VaultSemanticIds.receiveAddressQuantumSafeSeal,
      opening: id != null && _availableDisplayId == id,
      onOpened: () {
        if (mounted && controller.accountDisplayId == id) {
          setState(() => _openedDisplayId = id);
        }
      },
      onPressed:
          display == null &&
              !controller.busy &&
              !controller.homeConnectionBlocked
          ? () => unawaited(controller.revealAccount())
          : null,
    );
    if (display == null) return seal;
    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.expand,
      children: [
        _qr(display, opacity),
        if (!opened) Positioned.fill(child: seal),
      ],
    );
  }

  Widget _qr(AccountDisplay display, double opacity) => QrFramePlayer(
    frames: display.frames,
    isClosed: () => display.isClosed,
    label: ScreenCopy.addressQr,
    maxSide: _largePlate,
    quietZoneInPlate: true,
    platePadding: 12,
    semanticsIdentifierForPosition: (_) => VaultSemanticIds.receiveAddressQr,
    frameOpacity: opacity,
  );
}
