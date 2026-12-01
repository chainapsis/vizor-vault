import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../native/account_client.dart';
import '../../../core/native/presentation_preferences_client.dart';
import '../../../app/app_controller.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/app_messages.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/review_parts.dart' show AddressBlock;
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/qr/widgets/qr_frame_player.dart';
import '../../../core/qr/widgets/qr_presentation_surface.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

class ReceiveAddressScreen extends StatelessWidget {
  const ReceiveAddressScreen({
    super.key,
    required this.controller,
    this.presentationService,
  });

  static final _platformPresentation = PlatformQrPresentationClient();
  final AppController controller;
  final QrPresentationClient? presentationService;

  @override
  Widget build(BuildContext context) {
    final display = controller.accountDisplay;
    final id = controller.accountDisplayId;
    final wallet = controller.hasPassphraseWallet
        ? AppCopy.passphraseWallet
        : controller.homeWalletName;
    final blocked = controller.homeConnectionBlocked;
    final message = controller.accountMessage;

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
          if (id != null && display != null)
            QrPresentationSurface(
              key: ObjectKey(display),
              service: presentationService ?? _platformPresentation,
              id: id,
              boostBrightness: false,
              preparing: _qr(display, preparing: true),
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _qr(display),
                  const SizedBox(height: 12),
                  Text(
                    ScreenCopy.shieldedReceiveWallet(wallet),
                    textAlign: TextAlign.center,
                    style: context.type.callout.copyWith(
                      color: context.secondaryText,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 24),
                  GroupCard(
                    dividerIndent: 16,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 16,
                        ),
                        child: Semantics(
                          identifier: VaultSemanticIds.receiveAddressValue,
                          label: display.receiveAddress,
                          excludeSemantics: true,
                          child: AddressBlock(display.receiveAddress!),
                        ),
                      ),
                      Pressable(
                        scale: 0.985,
                        identifier: VaultSemanticIds.receiveAddressRotate,
                        semanticLabel: ScreenCopy.rotateAddress,
                        onPressed: blocked || controller.busy
                            ? null
                            : controller.rotateReceiveAddress,
                        builder: (context, pressed) => ColoredBox(
                          color: pressed
                              ? context.colors.surfaceSunken
                              : context.colors.surface,
                          child: const Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 14,
                            ),
                            child: Row(
                              children: [
                                VaultIcon(VaultGlyph.retry, size: 22),
                                SizedBox(width: 12),
                                Expanded(child: Text(ScreenCopy.rotateAddress)),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    ScreenCopy.receiveWalletExplanation(wallet),
                    textAlign: TextAlign.center,
                    style: context.type.callout.copyWith(
                      color: context.secondaryText,
                    ),
                  ),
                ],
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
          else if (controller.accountBusy)
            const Center(child: CircularProgressIndicator()),
        ],
        actions: [
          if (display == null && !blocked && !controller.busy)
            VaultButton.secondary(
              label: ScreenCopy.showMyAddress,
              onPressed: controller.revealAccount,
            ),
          VaultButton(
            label: ScreenCopy.done,
            onPressed: controller.closeAccountReveal,
          ),
          VaultButton.plain(
            label: ScreenCopy.checkAnAddress,
            icon: const VaultIcon(VaultGlyph.qrScan, size: 18),
            identifier: VaultSemanticIds.homeCheckReceiveAddress,
            onPressed: blocked || controller.busy
                ? null
                : controller.checkFromReceiveAddress,
          ),
        ],
      ),
    );
  }

  Widget _qr(AccountDisplay display, {bool preparing = false}) => QrFramePlayer(
    frames: display.frames,
    isClosed: () => display.isClosed,
    label: ScreenCopy.addressQr,
    maxSide: 200,
    quietZoneInPlate: true,
    platePadding: 12,
    preparing: preparing,
    semanticsIdentifierForPosition: (_) => VaultSemanticIds.receiveAddressQr,
  );
}
