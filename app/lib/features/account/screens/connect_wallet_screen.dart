import 'package:material_ui/material_ui.dart';

import '../../../app/app_controller.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/haptics.dart';
import '../../../core/design/motion/reveal.dart';
import '../../../core/design/theme/design_tokens.dart' show VaultMotion;
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/badge_note.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/scroll_affordance.dart';
import '../../../core/design/widgets/settings_toggle.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_toast_notice.dart';
import '../../../core/design/widgets/vault_logo.dart';

class ConnectWalletPage extends StatefulWidget {
  const ConnectWalletPage({super.key, required this.controller});
  final AppController controller;

  @override
  State<ConnectWalletPage> createState() => _ConnectWalletPageState();
}

class _ConnectWalletPageState extends State<ConnectWalletPage> {
  // The shielded and standard transparent keys always travel. The
  // post-quantum transparent keys are optional and off until asked for.
  bool _includeKeys = false;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final height = MediaQuery.sizeOf(context).height;
    final compact = height < 764;
    final gap = compact
        ? VaultSpace.sm
        : height < 850
        ? VaultSpace.md
        : VaultSpace.lg;
    final enabled =
        !controller.busy &&
        controller.hasLockedVault &&
        controller.hasAccountContextName;
    Future<void> reveal() async {
      controller.acknowledgeAccount(true);
      await controller.revealAccount(includePostQuantumKeys: _includeKeys);
    }

    final choices = GroupCard(
      elevated: false,
      children: [
        _PostQuantumKeysSwitch(
          value: _includeKeys,
          onChanged: enabled
              ? (value) => setState(() => _includeKeys = value)
              : null,
        ),
      ],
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
    final animate = !VaultMotion.reduced(context);
    Widget region(int index, Widget child) => Reveal(
      index: index,
      enabled: animate,
      replayOnReturn: false,
      child: child,
    );
    final guide = Column(
      children: [
        region(
          0,
          const _ConnectStep(
            1,
            'Vizor Wallet · 2nd phone',
            'Go to Import account › Connect Vizor Vault.',
          ),
        ),
        region(
          1,
          const _ConnectStep(
            2,
            'Vizor Vault · This phone',
            ScreenCopy.chooseAccountQr,
          ),
        ),
        region(
          2,
          const _ConnectStep(3, 'Vizor Wallet · 2nd phone', 'Scan the QR.'),
        ),
      ],
    );
    final options = Column(
      children: [
        SizedBox(height: gap),
        if (notice != null) ...[notice, SizedBox(height: gap)],
        BadgeNote(
          balanceText: notice == null,
          icon: VaultIcons.shield,
          text: "Vizor Wallet will see this vault's balance, activity and messages. It can't spend without Vizor Vault.",
        ),
        SizedBox(height: gap),
        choices,
      ],
    );
    return Semantics(
      identifier: VaultSemanticIds.screenAccountExport,
      container: true,
      child: StepScaffold(
        navigationTitle: 'Connect Vizor Wallet',
        onBack: controller.closeAccountReveal,
        handlesSystemBack: false,
        body: LayoutBuilder(
          builder: (context, bounds) {
            return ScrollAffordance(
              builder: (scroll) => SingleChildScrollView(
                controller: scroll,
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: bounds.maxHeight,
                      maxWidth: 528,
                    ),
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        24,
                        compact ? 8 : 12,
                        24,
                        gap - 4,
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [guide, region(3, options)],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        dockHorizontalPadding: ((MediaQuery.sizeOf(context).width - 480) / 2)
            .clamp(24.0, double.infinity),
        actions: [
          VaultButton(
            label: ScreenCopy.showQr,
            identifier: VaultSemanticIds.accountExportApprove,
            onPressed: enabled ? reveal : null,
          ),
        ],
      ),
    );
  }
}

/// The one optional part of the account QR. The whole row flips the switch.
class _PostQuantumKeysSwitch extends StatelessWidget {
  const _PostQuantumKeysSwitch({required this.value, required this.onChanged});
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final compact = MediaQuery.sizeOf(context).height < 764;
    final changed = onChanged;
    final flip = changed == null
        ? null
        : (bool next) {
            Haptics.toggle();
            changed(next);
          };
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          ScreenCopy.postQuantumTransparent,
          style: context.type.headline.copyWith(color: c.ink),
        ),
        SizedBox(height: compact ? 2 : 4),
        BalancedText(
          ScreenCopy.postQuantumTransparentDetail,
          style: context.type.callout.copyWith(color: c.inkSecondary),
        ),
      ],
    );
    final control = VaultSettingsToggle(
      value: value,
      available: true,
      onChanged: flip,
    );
    return Semantics(
      identifier: VaultSemanticIds.accountExportPostQuantum,
      label: ScreenCopy.postQuantumTransparent,
      hint: ScreenCopy.postQuantumTransparentDetail,
      toggled: value,
      enabled: flip != null,
      onTap: flip == null ? null : () => flip(!value),
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: flip == null ? null : () => flip(!value),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 12 : 16,
            vertical: compact ? 8 : 16,
          ),
          // At large text the switch moves under the words it belongs to.
          child: MediaQuery.textScalerOf(context).scale(1) > 1.5
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    words,
                    const SizedBox(height: 8),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: control,
                    ),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: words),
                    const SizedBox(width: 12),
                    control,
                  ],
                ),
        ),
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
    final size = MediaQuery.sizeOf(context);
    final gap = size.height < 764
        ? 12.0
        : size.height < 850
        ? 16.0
        : size.width >= 600
        ? 32.0
        : 24.0;
    return CustomPaint(
      painter: last
          ? null
          : _ConnectRail(c.hairline, Directionality.of(context)),
      child: Padding(
        padding: EdgeInsets.only(bottom: last ? 0 : gap),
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
