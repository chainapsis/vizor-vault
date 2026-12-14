import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app/app_controller.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/badge_note.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/review_parts.dart' show DetailsLink;
import '../../../core/design/widgets/scroll_affordance.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_toast_notice.dart';
import '../../../core/design/widgets/vault_logo.dart';

class ConnectWalletPage extends StatelessWidget {
  const ConnectWalletPage({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final disclosureInScroll =
        MediaQuery.textScalerOf(context).scale(16) > 20 ||
        MediaQuery.sizeOf(context).height < 700;
    // Testnet offers Quantum storage keys beside the shielded-only account QR.
    final split = controller.accountQuantumStorageAvailable;
    final enabled =
        !controller.busy &&
        controller.hasLockedVault &&
        controller.hasAccountContextName;
    Future<void> reveal({required bool quantumStorage}) async {
      controller.acknowledgeAccount(true);
      await controller.revealAccount(quantumStorage: quantumStorage);
    }

    final disclosure = Padding(
      padding: const EdgeInsets.only(bottom: VaultSpace.sm),
      child: BadgeNote(
        icon: VaultIcons.shield,
        balanceText: controller.accountMessage == null,
        text: "Vizor Wallet will see this vault's balance, activity and messages. It can't spend without Vizor Vault.",
      ),
    );
    Widget caption(String text) => Padding(
      padding: const EdgeInsets.only(top: VaultSpace.xxs),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: context.type.footnote.copyWith(
          color: context.colors.inkSecondary,
        ),
      ),
    );
    final primary = VaultButton(
      label: split ? ScreenCopy.showQrWithQuantumStorage : 'Show account QR',
      identifier: VaultSemanticIds.accountExportApprove,
      onPressed: enabled ? () => reveal(quantumStorage: split) : null,
    );
    final choices = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        primary,
        caption(ScreenCopy.quantumAccountContents),
        const SizedBox(height: Dock.gap),
        DetailsLink(
          label: ScreenCopy.shieldedOnly,
          identifier: VaultSemanticIds.accountExportShieldedOnly,
          onPressed: () {
            if (enabled) unawaited(reveal(quantumStorage: false));
          },
        ),
        caption(ScreenCopy.shieldedAccountContents),
      ],
    );
    final publicNote = Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        ScreenCopy.quantumStoragePublic,
        textAlign: TextAlign.center,
        style: context.type.footnote.copyWith(
          color: context.colors.inkSecondary,
        ),
      ),
    );
    final message = controller.accountMessage;
    final notice = message != null && !isVaultToastCode(message)
        ? Semantics(
            liveRegion: true,
            child: BadgeNote(
              icon: VaultIcons.warnLine,
              color: context.colors.warnInk,
              balanceText: false,
              text: AppCopy.message(message),
            ),
          )
        : null;
    return Semantics(
      identifier: VaultSemanticIds.screenAccountExport,
      container: true,
      child: StepScaffold(
        title: 'Connect Vizor Wallet',
        titleStyle: context.type.displaySmall,
        headingGap: 48,
        onBack: controller.closeAccountReveal,
        handlesSystemBack: false,
        content: [
          if (disclosureInScroll && notice != null) ...[
            notice,
            const SizedBox(height: VaultSpace.lg),
          ],
          const _ConnectStep(
            1,
            'Vizor Wallet · 2nd phone',
            'Go to Import account › Connect Vizor Vault.',
          ),
          _ConnectStep(
            2,
            'Vizor Vault · This phone',
            split ? ScreenCopy.chooseAccountQr : 'Tap Show account QR below.',
          ),
          const _ConnectStep(3, 'Vizor Wallet · 2nd phone', 'Scan the QR.'),
          if (disclosureInScroll) ...[
            const SizedBox(height: VaultSpace.lg),
            disclosure,
            if (split) publicNote,
          ],
        ],
        actions: [
          if (!disclosureInScroll) disclosure,
          if (!disclosureInScroll && notice != null) notice,
          if (split && !disclosureInScroll) publicNote,
          if (!split)
            primary
          else if (!disclosureInScroll)
            choices
          else
            // Reserve space for Back and the instructions even when the
            // two choices wrap across many lines at accessibility sizes.
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight:
                    (MediaQuery.sizeOf(context).height -
                        MediaQuery.paddingOf(context).vertical) /
                    3,
              ),
              child: ScrollAffordance(
                expand: false,
                builder: (scroll) =>
                    SingleChildScrollView(controller: scroll, child: choices),
              ),
            ),
        ],
      ),
    );
  }
}

class _ConnectStep extends StatelessWidget {
  const _ConnectStep(this.number, this.where, this.what);
  final int number;
  final String where, what;

  static const marker = LogoSize.lm;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final last = number == 3;
    return CustomPaint(
      painter: last
          ? null
          : _ConnectRail(c.hairline, Directionality.of(context)),
      child: Padding(
        padding: EdgeInsets.only(bottom: last ? 0 : 38),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              label: 'Step $number of 3.',
              excludeSemantics: true,
              child: number == 2
                  ? const VaultAppIcon(size: marker)
                  : const WalletAppIcon(size: marker),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(where, style: t.headline.copyWith(color: c.ink)),
                  const SizedBox(height: 2),
                  BalancedText(what, style: t.body.copyWith(color: c.ink)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConnectRail extends CustomPainter {
  const _ConnectRail(this.color, this.direction);
  final Color color;
  final TextDirection direction;

  @override
  void paint(Canvas canvas, Size size) {
    final marker = _ConnectStep.marker.points;
    final x = direction == TextDirection.rtl
        ? size.width - marker / 2
        : marker / 2;
    canvas.drawLine(
      Offset(x, marker + 6),
      Offset(x, size.height - 6),
      Paint()
        ..color = color
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_ConnectRail oldDelegate) =>
      oldDelegate.color != color || oldDelegate.direction != direction;
}
