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
import '../../../core/design/widgets/task_components.dart' show VaultQrPlate;
import '../../../core/qr/widgets/qr_frame_player.dart';
import '../../../core/qr/widgets/qr_presentation_surface.dart';
import '../../../core/design/widgets/vault_icon.dart';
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
  final _addressTextKey = GlobalKey();
  Size? _concealedSize;
  double? _concealedTextHeight;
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
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (id != null && display != null)
                KeyedSubtree(
                  key: _bodyKey,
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
                          child: _addressBody(display, wallet, opacity: 0),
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
                    onAvailable: () {
                      if (mounted && controller.accountDisplayId == id) {
                        setState(() => _availableDisplayId = id);
                      }
                    },
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: 1),
                      duration: VaultMotion.reduced(context)
                          ? VaultMotion.quick
                          : VaultMotion.entrance,
                      curve: VaultMotion.easeOut,
                      builder: (_, opacity, _) =>
                          _addressBody(display, wallet, opacity: opacity),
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
                _addressBody(null, wallet, opacity: 0)
              else if (controller.accountBusy && !showRetry)
                const Center(child: CircularProgressIndicator()),
              if (display != null || _concealedSize != null) ...[
                const SizedBox(height: 8),
                Visibility(
                  visible: display != null || _rotating,
                  maintainSize: true,
                  maintainState: true,
                  maintainAnimation: true,
                  child: _RotateAddressButton(
                    turns: _turns,
                    busy:
                        _rotating || (id != null && _availableDisplayId != id),
                    onPressed:
                        blocked || controller.busy || _availableDisplayId != id
                        ? null
                        : _rotate,
                  ),
                ),
              ],
            ],
          ),
        ],
        actions: [
          if (showRetry)
            VaultButton.secondary(
              label: ScreenCopy.showMyAddress,
              onPressed: controller.busy ? null : controller.revealAccount,
            ),
          VaultButton.plain(
            label: ScreenCopy.checkAnAddress,
            icon: const VaultIcon(VaultGlyph.qrScan, size: 18),
            identifier: VaultSemanticIds.homeCheckReceiveAddress,
            busy: _rotating,
            onPressed: blocked || (controller.busy && !_rotating)
                ? null
                : controller.checkFromReceiveAddress,
          ),
          done,
        ],
      ),
    );
  }

  Widget _addressBody(
    AccountDisplay? display,
    String wallet, {
    required double opacity,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (display != null)
        _qr(display, opacity)
      else
        const VaultQrPlate(size: 200, padding: 12, child: SizedBox.expand()),
      const SizedBox(height: 12),
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const PoolIcon(shielded: true),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              ScreenCopy.shieldedReceiveWallet(wallet),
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
            child: display == null
                ? SizedBox(height: _concealedTextHeight)
                : Semantics(
                    identifier: VaultSemanticIds.receiveAddressValue,
                    label: display.receiveAddress,
                    excludeSemantics: true,
                    child: KeyedSubtree(
                      key: _addressTextKey,
                      child: Opacity(
                        opacity: opacity,
                        child: AddressBlock(display.receiveAddress!),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    ],
  );

  Widget _qr(AccountDisplay display, double opacity) => QrFramePlayer(
    frames: display.frames,
    isClosed: () => display.isClosed,
    label: ScreenCopy.addressQr,
    maxSide: 200,
    quietZoneInPlate: true,
    platePadding: 12,
    semanticsIdentifierForPosition: (_) => VaultSemanticIds.receiveAddressQr,
    frameOpacity: opacity,
  );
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
