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

/// Moves My address between its two views like turning a page: the view
/// being left steps back and slides away while the chosen one comes forward.
/// The leaving copy is drawn without any address ([concealed]). Reduce Motion
/// switches at once.
class _KindSwitchTransition extends StatefulWidget {
  const _KindSwitchTransition({
    required this.quantumSafe,
    required this.concealed,
    required this.child,
  });

  final bool quantumSafe;
  final Widget Function(bool quantumSafe) concealed;
  final Widget child;

  @override
  State<_KindSwitchTransition> createState() => _KindSwitchTransitionState();
}

class _KindSwitchTransitionState extends State<_KindSwitchTransition>
    with SingleTickerProviderStateMixin {
  static const _curve = Cubic(0.32, 0.72, 0, 1);
  static const _recede = .06;
  late final AnimationController _switch = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
    value: 1,
  );
  bool? _from;

  @override
  void didUpdateWidget(_KindSwitchTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.quantumSafe == oldWidget.quantumSafe) return;
    if (VaultMotion.reduced(context)) {
      _from = null;
      _switch.value = 1;
      return;
    }
    _from = oldWidget.quantumSafe;
    _switch.forward(from: 0).whenCompleteOrCancel(() {
      if (mounted) setState(() => _from = null);
    });
  }

  @override
  void dispose() {
    _switch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final from = _from;
    if (from == null) return widget.child;
    return LayoutBuilder(
      builder: (context, box) => AnimatedBuilder(
        animation: _switch,
        builder: (context, _) {
          final t = _curve.transform(_switch.value);
          // Quantum-Safe sits to the right of Shielded.
          final direction = widget.quantumSafe ? 1.0 : -1.0;
          final travel = box.maxWidth + 24;
          Widget place(Widget child, double page) {
            final distance = page.abs().clamp(0.0, 1.0);
            return Transform.translate(
              offset: Offset(page * travel, 0),
              child: Transform.scale(
                scale: 1 - _recede * distance,
                child: Opacity(opacity: 1 - .5 * distance, child: child),
              ),
            );
          }

          return Stack(
            alignment: Alignment.topCenter,
            clipBehavior: Clip.none,
            children: [
              IgnorePointer(
                child: ExcludeSemantics(
                  child: place(widget.concealed(from), -direction * t),
                ),
              ),
              place(widget.child, direction * (1 - t)),
            ],
          );
        },
      ),
    );
  }
}

/// Two equal choices; the selected one sits on the raised surface. When a
/// label cannot fit on one line beside the other, the choices stack instead.
class _AddressKindSwitch extends StatelessWidget {
  const _AddressKindSwitch({
    required this.quantumSafe,
    required this.onChanged,
  });

  final bool quantumSafe;
  final ValueChanged<bool>? onChanged;

  static const _labels = [
    ScreenCopy.shieldedAddressKind,
    ScreenCopy.quantumSafeAddressKind,
  ];

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    TextStyle styleFor(bool selected) => context.type.callout.copyWith(
      color: selected ? colors.ink : colors.inkSecondary,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
    );
    Widget option(bool value, String identifier, {bool sliding = false}) {
      final selected = value == quantumSafe;
      final label = _labels[value ? 1 : 0];
      return Pressable(
        identifier: identifier,
        semanticLabel: label,
        selected: selected,
        onPressed: onChanged == null || selected
            ? null
            : () => onChanged!(value),
        child: AnimatedContainer(
          duration: VaultMotion.reduced(context)
              ? Duration.zero
              : VaultMotion.base,
          curve: VaultMotion.easeOut,
          constraints: const BoxConstraints(minHeight: 40),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          // In a row one shared thumb slides under the choices instead.
          decoration: BoxDecoration(
            color: selected && !sliding ? colors.surface : null,
            borderRadius: BorderRadius.circular(10),
            border: selected && !sliding
                ? Border.all(color: colors.hairline)
                : null,
          ),
          child: AnimatedDefaultTextStyle(
            duration: VaultMotion.reduced(context)
                ? Duration.zero
                : const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            style: styleFor(selected),
            child: Text(label, textAlign: TextAlign.center),
          ),
        ),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceSunken,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scaler = MediaQuery.textScalerOf(context);
            final widest = _labels
                .map((label) {
                  final painter = TextPainter(
                    text: TextSpan(text: label, style: styleFor(true)),
                    textScaler: scaler,
                    textDirection: Directionality.of(context),
                    maxLines: 1,
                  )..layout();
                  final width = painter.width;
                  painter.dispose();
                  return width;
                })
                .reduce(math.max);
            final side = (constraints.maxWidth - 4) / 2;
            final shielded = option(
              false,
              VaultSemanticIds.receiveAddressShielded,
            );
            final quantum = option(
              true,
              VaultSemanticIds.receiveAddressQuantumSafe,
            );
            if (widest + 24 > side) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [shielded, const SizedBox(height: 4), quantum],
              );
            }
            return Stack(
              children: [
                AnimatedPositioned(
                  duration: VaultMotion.reduced(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 160),
                  curve: Curves.easeOut,
                  top: 0,
                  bottom: 0,
                  left: quantumSafe ? side + 4 : 0,
                  width: side,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: colors.hairline),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: option(
                        false,
                        VaultSemanticIds.receiveAddressShielded,
                        sliding: true,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: option(
                        true,
                        VaultSemanticIds.receiveAddressQuantumSafe,
                        sliding: true,
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Spend only space left after the actual owner/address layout on a larger QR.
class _ReceiveAddressLayout extends MultiChildRenderObjectWidget {
  _ReceiveAddressLayout({
    required this.availableHeight,
    required this.maxSide,
    required Widget qr,
    required Widget details,
  }) : super(children: [qr, details]);
  final double availableHeight, maxSide;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _ReceiveAddressLayoutBox(availableHeight, maxSide);

  @override
  void updateRenderObject(BuildContext context, _ReceiveAddressLayoutBox box) {
    box.update(availableHeight, maxSide);
  }
}

class _ReceiveAddressParentData extends ContainerBoxParentData<RenderBox> {}

class _ReceiveAddressLayoutBox extends RenderBox
    with
        ContainerRenderObjectMixin<
          RenderBox,
          ContainerBoxParentData<RenderBox>
        >,
        RenderBoxContainerDefaultsMixin<
          RenderBox,
          ContainerBoxParentData<RenderBox>
        > {
  _ReceiveAddressLayoutBox(this._availableHeight, this._maxSide);
  double _availableHeight, _maxSide;

  void update(double height, double side) {
    if (height == _availableHeight && side == _maxSide) return;
    _availableHeight = height;
    _maxSide = side;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! ContainerBoxParentData<RenderBox>) {
      child.parentData = _ReceiveAddressParentData();
    }
  }

  @override
  void performLayout() {
    final qr = firstChild!, details = lastChild!;
    final width = constraints.maxWidth;
    details.layout(BoxConstraints.tightFor(width: width), parentUsesSize: true);
    final largest = math.min(_maxSide, width);
    final side = (_availableHeight - details.size.height)
        .clamp(math.min(_compactPlate, largest), largest)
        .toDouble();
    qr.layout(
      BoxConstraints.tightFor(width: side, height: side),
      parentUsesSize: true,
    );
    (qr.parentData! as ContainerBoxParentData<RenderBox>).offset = Offset(
      (width - side) / 2,
      0,
    );
    (details.parentData! as ContainerBoxParentData<RenderBox>).offset = Offset(
      0,
      side,
    );
    size = constraints.constrain(Size(width, side + details.size.height));
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

class _RotateAddressButton extends StatelessWidget {
  const _RotateAddressButton({
    required this.turns,
    required this.onPressed,
    required this.busy,
  });
  final int turns;
  final bool busy;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Center(
    child: Pressable(
      identifier: VaultSemanticIds.receiveAddressRotate,
      semanticLabel: ScreenCopy.rotateAddress,
      onPressed: onPressed,
      builder: (context, pressed) {
        final ink = pressed || (onPressed == null && !busy)
            ? context.colors.inkSecondary
            : context.colors.ink;
        return ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TweenAnimationBuilder<double>(
                  key: ValueKey(turns),
                  tween: Tween(
                    begin: turns == 0 ? 0 : (turns - 1) * .5,
                    end: turns * .5,
                  ),
                  duration: VaultMotion.reduced(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 300),
                  curve: VaultMotion.easeOut,
                  builder: (_, value, child) => Transform.rotate(
                    angle: value * 2 * math.pi,
                    child: child,
                  ),
                  child: VaultIcon(VaultGlyph.retry, size: 22, color: ink),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    ScreenCopy.rotateAddress,
                    style: context.type.body.copyWith(
                      color: ink,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
