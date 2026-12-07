import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../app/app_controller.dart';
import '../../../core/copy/shell_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../native/security_log_client.dart';

/// Only the exact, still-open base vault can render these private local events.
class SecurityLogScreen extends StatefulWidget {
  const SecurityLogScreen({
    super.key,
    required this.controller,
    required this.session,
    required this.epoch,
    this.client = const PlatformSecurityLogClient(),
  });
  final AppController controller;
  final String session;
  final int epoch;
  final SecurityLogClient client;
  @override
  State<SecurityLogScreen> createState() => _SecurityLogScreenState();
}

class _SecurityLogScreenState extends State<SecurityLogScreen> {
  List<SecurityLogEvent>? _events;
  bool _failed = false;
  bool get _current =>
      widget.controller.securityLogSession == widget.session &&
      widget.controller.walletPresentationEpoch == widget.epoch;
  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    if (!_current) return;
    try {
      final events = await widget.client.read(widget.session);
      if (mounted && _current) {
        setState(() {
          _events = events;
          _failed = false;
        });
      }
    } catch (_) {
      if (mounted && _current) {
        setState(() => _failed = true);
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      if (!_current) return const SizedBox.shrink();
      if (_failed) {
        void close() => Navigator.of(context).pop();
        return Semantics(
          identifier: VaultSemanticIds.screenSecurityLog,
          container: true,
          child: ResultScaffold(
            hero: const ResultBadge(tone: ResultTone.warn),
            title: ScreenCopy.securityLogCouldNotBeLoaded,
            detail: 'Local events only. No amounts or addresses stored.',
            onClose: close,
            actions: [
              VaultButton(label: ScreenCopy.tryAgain, onPressed: _read),
              ResultAction(
                label: ScreenCopy.close,
                onPressed: close,
                identifier: VaultSemanticIds.actionPageClose,
              ),
            ],
          ),
        );
      }
      return Semantics(
        identifier: VaultSemanticIds.screenSecurityLog,
        container: true,
        child: StepScaffold(
          onBack: () => Navigator.of(context).pop(),
          navigationTitle: 'Security log',
          content: [
            const Note('Local events only. No amounts or addresses stored.'),
            const SizedBox(height: 28),
            if (_events == null)
              Row(
                children: [
                  const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 12),
                  Text(ShellCopy.loading, style: context.type.body),
                ],
              )
            else if (_events!.isEmpty)
              Center(
                child: Text(
                  'No events yet.',
                  style: context.type.body.copyWith(
                    color: context.colors.inkSecondary,
                  ),
                ),
              )
            else ...[
              for (final (index, event) in _events!.indexed)
                SecurityLogEntry(
                  event: event,
                  last: index == _events!.length - 1,
                ),
            ],
            const SizedBox(height: 24),
            Text(
              'Vizor Vault keeps the last 20 events.',
              style: context.type.footnote.copyWith(
                color: context.colors.inkSecondary,
              ),
            ),
          ],
        ),
      );
    },
  );
}

class SecurityLogEntry extends StatelessWidget {
  const SecurityLogEntry({super.key, required this.event, required this.last});
  final SecurityLogEvent event;
  final bool last;
  static const circle = 32.0;
  IconData get icon => switch (event.kind) {
    SecurityEventKind.signed => VaultIcons.sign,
    SecurityEventKind.sharedKeys => VaultIcons.key,
    SecurityEventKind.wifi || SecurityEventKind.network => VaultIcons.wifi,
    SecurityEventKind.bluetooth => VaultIcons.bluetooth,
    SecurityEventKind.cellular => VaultIcons.network,
    SecurityEventKind.ignored => VaultIcons.alert,
    SecurityEventKind.settings => VaultIcons.settings,
    SecurityEventKind.created ||
    SecurityEventKind.restored => VaultIcons.wallet,
  };
  String _time() {
    final local = event.timestamp.toLocal(), now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(local.year, local.month, local.day);
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final prefix = day == today
        ? 'Today'
        : day == today.subtract(const Duration(days: 1))
        ? 'Yesterday'
        : '${months[local.month - 1]} ${local.day}';
    return '$prefix · ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final title = context.type.body.copyWith(
      color: c.ink,
      fontWeight: FontWeight.w500,
    );
    final time = context.type.callout.copyWith(color: c.inkSecondary);
    final scaler = MediaQuery.textScalerOf(context);
    final center =
        math.max(
          scaler.scale(title.fontSize!) * title.height! +
              2 +
              scaler.scale(time.fontSize!) * time.height!,
          circle,
        ) /
        2;
    return MergeSemantics(
      child: CustomPaint(
        painter: _SecurityRail(
          line: last ? null : c.hairline,
          center: center,
          rtl: Directionality.of(context) == TextDirection.rtl,
        ),
        child: Padding(
          padding: EdgeInsets.only(bottom: last ? 0 : 22),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.only(top: center - circle / 2),
                child: Container(
                  width: circle,
                  height: circle,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: event.kind.warning ? c.warn : c.primary,
                    shape: BoxShape.circle,
                  ),
                  child: ExcludeSemantics(
                    child: Icon(
                      icon,
                      size: 18,
                      color: event.kind.warning ? c.onWarn : c.onPrimary,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(event.kind.label, style: title),
                    const SizedBox(height: 2),
                    Text(_time(), style: time),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SecurityRail extends CustomPainter {
  const _SecurityRail({
    required this.line,
    required this.center,
    required this.rtl,
  });
  final Color? line;
  final double center;
  final bool rtl;
  @override
  void paint(Canvas canvas, Size size) {
    if (line == null) return;
    final x = rtl ? size.width - 16 : 16.0;
    final bottom = size.height + center - 21;
    if (bottom > center + 21) {
      canvas.drawLine(
        Offset(x, center + 21),
        Offset(x, bottom),
        Paint()
          ..color = line!
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(_SecurityRail oldDelegate) =>
      oldDelegate.line != line ||
      oldDelegate.center != center ||
      oldDelegate.rtl != rtl;
}
