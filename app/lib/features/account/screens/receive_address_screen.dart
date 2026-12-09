import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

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
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/qr/widgets/qr_frame_player.dart';
import '../../../core/qr/widgets/qr_presentation_surface.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/widgets/vault_components.dart'
    show VaultCautionCard;
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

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
  AppController get controller => widget.controller;
  int _turns = 0;
  final _bodyKey = GlobalKey();
  Size? _concealedSize;
  bool _rotating = false;

  @override
  void didUpdateWidget(covariant ReceiveAddressScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, controller)) {
      _concealedSize = null;
      _rotating = false;
      _turns = 0;
    }
  }

  void _rememberBodySize() {
    final box = _bodyKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize && box.attached) _concealedSize = box.size;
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
  Widget build(BuildContext context) {
    // A controller-driven close (including system Back) clears private pixels
    // immediately. Retain only their layout size during the exact cleanup wait.
    _rememberBodySize();
    final display = controller.accountDisplay;
    if (display == null && !controller.accountBusy) _concealedSize = null;
    final id = controller.accountDisplayId;
    final wallet = controller.hasPassphraseWallet
        ? AppCopy.passphraseWallet
        : controller.homeWalletName;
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
        child: ResultScaffold(
          showBack: false,
          handlesSystemBack: false,
          hero: const ResultBadge(tone: ResultTone.warn),
          title: ScreenCopy.addressCannotBeShown,
          detail: AppCopy.message(message),
          actions: [
            VaultButton(
              label: ScreenCopy.close,
              onPressed: controller.closeAccountReveal,
              identifier: VaultSemanticIds.actionPageClose,
            ),
          ],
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
        title: ScreenCopy.myAddress,
        content: [
          if (controller.quantumSafeReceiveAvailable) ...[
            _AddressKindSwitch(
              quantumSafe: controller.receiveQuantumSafe,
              onChanged: blocked || controller.busy
                  ? null
                  : (quantumSafe) => unawaited(
                      controller.selectReceiveAddress(quantumSafe: quantumSafe),
                    ),
            ),
            const SizedBox(height: 20),
          ],
          if (id != null && display != null)
            KeyedSubtree(
              key: _bodyKey,
              child: QrPresentationSurface(
                key: ObjectKey(display),
                service: widget.presentationService ?? _platformPresentation,
                id: id,
                boostBrightness: false,
                // Reserve the exact incoming layout without exposing private
                // pixels, semantics or controls before native presentation.
                preparing: ExcludeSemantics(
                  child: IgnorePointer(
                    child: TickerMode(
                      enabled: false,
                      child: Opacity(
                        opacity: 0,
                        child: _addressBody(display, wallet, true),
                      ),
                    ),
                  ),
                ),
                onUnavailable: (_) {
                  if (controller.accountDisplayId == id) {
                    unawaited(
                      controller.closeAccountReveal(
                        returnHome: false,
                        message: AppMessage.accountQrPresentationFailed,
                      ),
                    );
                  }
                },
                child: _addressBody(display, wallet, blocked),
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
            // Keep geometry only: the old native display is already closed.
            SizedBox.fromSize(size: _concealedSize)
          else if (controller.accountBusy && !showRetry)
            const Center(child: CircularProgressIndicator()),
        ],
        actions: [
          if (showRetry)
            VaultButton.secondary(
              label: controller.receiveQuantumSafe
                  ? ScreenCopy.showQuantumSafeAddress
                  : ScreenCopy.showMyAddress,
              onPressed: controller.busy ? null : controller.revealAccount,
            ),
          VaultButton.plain(
            label: ScreenCopy.checkAnAddress,
            icon: const VaultIcon(VaultGlyph.qrScan, size: 18),
            identifier: VaultSemanticIds.homeCheckReceiveAddress,
            onPressed: blocked || controller.busy
                ? null
                : controller.checkFromReceiveAddress,
          ),
          done,
        ],
      ),
    );
  }

  Widget _addressBody(AccountDisplay display, String wallet, bool blocked) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Native concealment removes the old display before this one
          // arrives. Animate only the new QR; never retain old frames.
          TweenAnimationBuilder<double>(
            key: ValueKey(_turns),
            tween: Tween(begin: _turns == 0 ? 1 : .96, end: 1),
            duration: VaultMotion.reduced(context)
                ? Duration.zero
                : const Duration(milliseconds: 240),
            curve: VaultMotion.easeOut,
            builder: (_, value, child) =>
                Transform.scale(scale: value, child: child),
            child: _qr(display),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (display.quantumSafe)
                Icon(VaultIcons.shield, size: 16, color: context.secondaryText)
              else
                const PoolIcon(shielded: true),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  display.quantumSafe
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
          const SizedBox(height: 24),
          GroupCard(
            dividerIndent: 16,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Semantics(
                  identifier: VaultSemanticIds.receiveAddressValue,
                  label: display.receiveAddress,
                  excludeSemantics: true,
                  child: AnimatedSize(
                    duration: VaultMotion.reduced(context)
                        ? Duration.zero
                        : VaultMotion.base,
                    curve: VaultMotion.easeOut,
                    alignment: Alignment.topCenter,
                    child: TweenAnimationBuilder<double>(
                      key: ValueKey(_turns),
                      tween: Tween(begin: _turns == 0 ? 1 : 0, end: 1),
                      duration: VaultMotion.reduced(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 240),
                      curve: VaultMotion.easeOut,
                      builder: (_, value, child) => Opacity(
                        opacity: value,
                        child: Transform.translate(
                          offset: Offset(0, 6 * (1 - value)),
                          child: child,
                        ),
                      ),
                      child: AddressBlock(display.receiveAddress!),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (display.quantumSafe) ...[
            const SizedBox(height: 16),
            const VaultCautionCard(text: ScreenCopy.quantumSafeAddressLinked),
          ] else ...[
            const SizedBox(height: 8),
            _RotateAddressButton(
              turns: _turns,
              onPressed: blocked || controller.busy ? null : _rotate,
            ),
          ],
        ],
      );

  Widget _qr(AccountDisplay display) => QrFramePlayer(
    frames: display.frames,
    isClosed: () => display.isClosed,
    label: ScreenCopy.addressQr,
    maxSide: 200,
    quietZoneInPlate: true,
    platePadding: 12,
    semanticsIdentifierForPosition: (_) => VaultSemanticIds.receiveAddressQr,
  );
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
    Widget option(bool value, String identifier) {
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
          decoration: BoxDecoration(
            color: selected ? colors.surface : null,
            borderRadius: BorderRadius.circular(10),
            border: selected ? Border.all(color: colors.hairline) : null,
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: styleFor(selected),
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
            return Row(
              children: [
                Expanded(child: shielded),
                const SizedBox(width: 4),
                Expanded(child: quantum),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _RotateAddressButton extends StatelessWidget {
  const _RotateAddressButton({required this.turns, required this.onPressed});
  final int turns;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Center(
    child: Pressable(
      identifier: VaultSemanticIds.receiveAddressRotate,
      semanticLabel: ScreenCopy.rotateAddress,
      onPressed: onPressed,
      builder: (context, pressed) {
        final ink = pressed || onPressed == null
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
