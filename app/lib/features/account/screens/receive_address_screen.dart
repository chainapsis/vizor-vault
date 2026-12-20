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
import '../../../core/qr/qr_frame.dart';
import '../../../core/qr/widgets/qr_frame_player.dart';
import '../../../core/qr/widgets/qr_presentation_surface.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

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

class _ReceiveAddressScreenState extends State<ReceiveAddressScreen>
    with SingleTickerProviderStateMixin {
  static final _platformPresentation = PlatformQrPresentationClient();
  // The 16/16pt scroll padding and the 8pt + 48pt Rotate row. At larger text
  // the plate retains its existing compact 200pt limit. The address switch
  // adds its 48pt row and 12pt gap. The Quantum-Safe page has no Rotate row
  // but keeps its space. Each page sizes its plate around its own address.
  static const _scrollPadding = EdgeInsets.fromLTRB(24, 16, 24, 16);
  static const _switchGap = 12.0;
  static const _switchHeight = 48 + _switchGap;
  static final double _nonAddressBodyHeight =
      _scrollPadding.vertical + _switchHeight + 8 + 48;
  AppController get controller => widget.controller;
  int _turns = 0;
  final _bodyKey = GlobalKey();
  final _shieldedTextKey = GlobalKey();
  Size? _concealedSize;
  double? _concealedTextHeight;
  static const _pageCurve = Cubic(0.32, 0.72, 0, 1);

  /// 0 is the shielded page and 1 the Quantum-Safe one, also under a finger.
  late final _page = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
    value: controller.receiveQuantumSafe ? 1 : 0,
  );
  bool _rotating = false;
  String? _availableDisplayId;

  @override
  void didUpdateWidget(covariant ReceiveAddressScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, controller)) {
      _concealedSize = null;
      _concealedTextHeight = null;
      _rotating = false;
      _turns = 0;
      _availableDisplayId = null;
      _page.value = controller.receiveQuantumSafe ? 1 : 0;
    }
  }

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  /// Tap and swipe share this one change, so a switch ticks once.
  void _choose(bool quantumSafe) {
    controller.selectReceiveAddress(quantumSafe: quantumSafe);
    if (controller.receiveQuantumSafe == quantumSafe) Haptics.pick();
  }

  void _settlePage() {
    final target = controller.receiveQuantumSafe ? 1.0 : 0.0;
    if (VaultMotion.reduced(context)) {
      _page.value = target;
    } else {
      _page.animateTo(target, curve: _pageCurve);
    }
  }

  void _rememberBodySize() {
    final box = _bodyKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize && box.attached) _concealedSize = box.size;
    final text =
        _shieldedTextKey.currentContext?.findRenderObject() as RenderBox?;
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
                  _AddressKindSwitch(
                    quantumSafe: controller.receiveQuantumSafe,
                    onChanged: blocked || controller.busy
                        ? null
                        : (quantumSafe) {
                            _choose(quantumSafe);
                            _settlePage();
                          },
                  ),
                  const SizedBox(height: _switchGap),
                  if (id != null && display != null)
                    KeyedSubtree(
                      key: _bodyKey,
                      // One lease covers both pages of this display.
                      child: QrPresentationSurface(
                        key: ObjectKey(display),
                        service:
                            widget.presentationService ?? _platformPresentation,
                        id: id,
                        boostBrightness: false,
                        // Reserve the exact incoming layout without exposing private
                        // pixels, semantics or controls before native presentation.
                        preparing: ExcludeSemantics(
                          child: IgnorePointer(
                            child: TickerMode(
                              enabled: false,
                              child: _pages(
                                context,
                                display,
                                wallet,
                                bounds,
                                kAlwaysDismissedAnimation,
                              ),
                            ),
                          ),
                        ),
                        onUnavailable: (_) {
                          if (controller.accountDisplayId == id) {
                            unawaited(
                              controller.closeAccountReveal(
                                returnHome: false,
                                message: AppMessage.accountDisplayFailed,
                              ),
                            );
                          }
                        },
                        onAvailable: () {
                          if (mounted && controller.accountDisplayId == id) {
                            setState(() => _availableDisplayId = id);
                          }
                        },
                        child: _AddressEntrance(
                          key: ValueKey(id),
                          builder: (fade) =>
                              _pages(context, display, wallet, bounds, fade),
                        ),
                      ),
                    )
                  else if (message != null)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        AppCopy.message(message),
                        textAlign: TextAlign.center,
                      ),
                    )
                  else if (controller.accountBusy && _concealedSize != null)
                    // Keep only public surfaces and geometry after retirement.
                    _pages(
                      context,
                      null,
                      wallet,
                      bounds,
                      kAlwaysDismissedAnimation,
                    )
                  else if (controller.accountBusy && !showRetry)
                    const Center(child: Text('Preparing address…')),
                  if (display != null || _concealedSize != null) ...[
                    const SizedBox(height: 8),
                    // Only the shielded address rotates. The row leaves with its
                    // page and keeps its space, so nothing below moves.
                    AnimatedBuilder(
                      animation: _page,
                      builder: (_, child) => Visibility(
                        visible:
                            (display != null || _rotating) && _page.value < .5,
                        maintainSize: true,
                        maintainState: true,
                        maintainAnimation: true,
                        child: Opacity(
                          opacity: (1 - 2 * _page.value).clamp(0.0, 1.0),
                          child: child,
                        ),
                      ),
                      child: _RotateAddressButton(
                        turns: _turns,
                        busy:
                            _rotating ||
                            (id != null && _availableDisplayId != id),
                        onPressed:
                            blocked ||
                                controller.busy ||
                                controller.receiveQuantumSafe ||
                                _availableDisplayId != id
                            ? null
                            : _rotate,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        actions: [
          if (showRetry)
            VaultButton.secondary(
              label: ScreenCopy.showMyAddress,
              onPressed: controller.busy ? null : controller.revealAccount,
            ),
          done,
        ],
      ),
    );
  }

  /// [context] is inside the task frame, so a hinge pane sizes the plate.
  Widget _pages(
    BuildContext context,
    AccountDisplay? display,
    String wallet,
    BoxConstraints bounds,
    Animation<double> opacity,
  ) {
    Widget page(bool quantumSafe) => _addressBody(
      context,
      display,
      wallet,
      opacity: opacity,
      availableHeight: bounds.maxHeight - _nonAddressBodyHeight,
      quantumSafe: quantumSafe,
    );
    return _AddressPages(
      page: _page,
      quantumSafe: controller.receiveQuantumSafe,
      onChanged:
          display == null || controller.busy || controller.homeConnectionBlocked
          ? null
          : _choose,
      onSettle: _settlePage,
      shielded: page(false),
      quantum: page(true),
    );
  }

  /// One page. Without a [display] it keeps only public surfaces and geometry.
  Widget _addressBody(
    BuildContext context,
    AccountDisplay? display,
    String wallet, {
    required Animation<double> opacity,
    required double availableHeight,
    required bool quantumSafe,
  }) {
    final (address, frames) = quantumSafe
        ? (display?.quantumSafe?.address, display?.quantumSafe?.frames)
        : (display?.receiveAddress, display?.frames);
    return _ReceiveAddressLayout(
      availableHeight: availableHeight,
      maxSide:
          MediaQuery.sizeOf(context).width >= 375 &&
              MediaQuery.textScalerOf(context).scale(16) <= 16
          ? _largePlate
          : _compactPlate,
      qr: display != null && frames != null
          ? _qr(display, frames, opacity)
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
                child: address == null
                    ? SizedBox(height: _concealedTextHeight)
                    : Semantics(
                        identifier: VaultSemanticIds.receiveAddressValue,
                        label: address,
                        excludeSemantics: true,
                        child: KeyedSubtree(
                          key: quantumSafe ? null : _shieldedTextKey,
                          child: FadeTransition(
                            opacity: opacity,
                            child: AddressBlock(address),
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
  Widget _qr(
    AccountDisplay display,
    List<QrFrame> frames,
    Animation<double> opacity,
  ) => QrFramePlayer(
    frames: frames,
    isClosed: () => display.isClosed,
    label: ScreenCopy.addressQr,
    maxSide: _largePlate,
    quietZoneInPlate: true,
    platePadding: 12,
    semanticsIdentifierForPosition: (_) => VaultSemanticIds.receiveAddressQr,
    frameFade: opacity,
  );
}

/// Share one entrance clock between the matrix and text, leaving the public
/// plate and page geometry fixed. Never retain a replaced display.
class _AddressEntrance extends StatefulWidget {
  const _AddressEntrance({super.key, required this.builder});
  final Widget Function(Animation<double>) builder;

  @override
  State<_AddressEntrance> createState() => _AddressEntranceState();
}

class _AddressEntranceState extends State<_AddressEntrance>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: VaultMotion.entrance,
  );
  late final _fade = _controller.drive(CurveTween(curve: VaultMotion.easeOut));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = VaultMotion.reduced(context);
    if (_controller.isDismissed && !_controller.isAnimating) {
      _controller.duration = reduced ? VaultMotion.quick : VaultMotion.entrance;
      _controller.forward();
    } else if (reduced) {
      _controller.value = 1;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_fade);
}
