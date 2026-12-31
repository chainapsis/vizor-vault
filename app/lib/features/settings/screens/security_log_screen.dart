import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../app/app_controller.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/vault_result.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../native/security_log_client.dart';

/// Only the exact, still-open vault can render these private local events. The
/// passphrase-account vault shows its in-memory log on the same screen as the standard vault.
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
  bool _reading = false;
  late bool _wasCurrent;

  /// The vault context (standard or passphrase-account, with its generation) these rows
  /// belong to. Closing an passphrase-account vault keeps the session and epoch, so rows
  /// are bound to this too.
  late final Object _context = widget.controller.walletDisplayContextToken;
  bool _retiring = false;

  /// Lock or a context change: these rows can never belong to the open vault again.
  bool get _stale =>
      widget.controller.walletPresentationEpoch != widget.epoch ||
      widget.controller.walletDisplayContextToken != _context;

  /// A brief inactive state also clears the session; rows are only hidden then.
  bool get _current =>
      widget.controller.securityLogSession == widget.session && !_stale;
  @override
  void initState() {
    super.initState();
    _wasCurrent = _current;
    widget.controller.addListener(_controllerChanged);
    _read();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_controllerChanged);
    super.dispose();
  }

  /// Drops the rows and leaves, rather than keeping a blank page over another vault.
  void _controllerChanged() {
    final current = _current;
    final returned = current && !_wasCurrent;
    _wasCurrent = current;
    if (!_stale) {
      if (returned && _events == null) _read();
      return;
    }
    if (_events != null) setState(() => _events = null);
    if (_retiring) return;
    _retiring = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive && !route.isFirst) {
        Navigator.of(context).removeRoute(route);
      }
    });
  }

  Future<void> _read() async {
    if (!_current || _reading) return;
    _reading = true;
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
    } finally {
      _reading = false;
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      if (!_current) return const SizedBox.shrink();
      if (_failed) {
        return SecurityLogFailure(
          onClose: () => Navigator.of(context).pop(),
          onRetry: _read,
        );
      }
      final page = Semantics(
        identifier: VaultSemanticIds.screenSecurityLog,
        container: true,
        child: StepScaffold(
          onBack: () => Navigator.of(context).pop(),
          navigationTitle: 'Security log',
          content: [
            const Note('Local events only. No amounts or addresses stored.'),
            const SizedBox(height: 28),
            // The log is one region regardless of row count or read timing.
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_events == null)
                  Text('Loading events…', style: context.type.body)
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
              ],
            ),
            const SizedBox(height: 24),
            Text(
              'Recent events for this vault.',
              style: context.type.footnote.copyWith(
                color: context.colors.inkSecondary,
              ),
            ),
          ],
        ),
      );
      return VaultTaskFrame(
        backgroundColor: context.colors.canvas,
        // Keep the navigation bar and one event with its date visible.
        minimum: VaultTaskMinimum.withoutDock(context, 54),
        child: page,
      );
    },
  );
}

/// Shared error presentation for opening or reading the existing log.
class SecurityLogFailure extends StatelessWidget {
  const SecurityLogFailure({
    super.key,
    required this.onClose,
    required this.onRetry,
  });
  final VoidCallback onClose, onRetry;

  @override
  Widget build(BuildContext context) => VaultTaskFrame(
    backgroundColor: context.colors.canvas,
    // Reserve the bar, both actions and one line of guidance.
    minimum: VaultTaskMinimum.withContent(
      context,
      22,
      fixedHeight: VaultTaskMinimum.barAndTwoActions,
    ),
    child: Semantics(
      identifier: VaultSemanticIds.screenSecurityLog,
      container: true,
      child: VaultResult(
        variant: VaultResultVariant.retry,
        title: ScreenCopy.securityLogCouldNotBeLoaded,
        detail: 'Local events only. No amounts or addresses stored.',
        onClose: onClose,
        primaryAction: VaultResultAction(
          label: ScreenCopy.tryAgain,
          onPressed: onRetry,
        ),
        secondaryActions: [
          VaultResultAction(
            label: ScreenCopy.close,
            onPressed: onClose,
            identifier: VaultSemanticIds.actionPageClose,
          ),
        ],
      ),
    ),
  );
}

class SecurityLogEntry extends StatelessWidget {
  const SecurityLogEntry({super.key, required this.event, required this.last});
  final SecurityLogEvent event;
  final bool last;
  static const circle = 32.0;
  IconData get icon => switch (event.kind) {
    SecurityEventKind.signed => VaultIcons.sign,
    SecurityEventKind.network => VaultIcons.wifi,
    SecurityEventKind.ignored => VaultIcons.alert,
    SecurityEventKind.settings => VaultIcons.settings,
    SecurityEventKind.phraseViewed => VaultIcons.key,
    SecurityEventKind.failedUnlock => VaultIcons.password,
    SecurityEventKind.created ||
    SecurityEventKind.restored => VaultIcons.wallet,
  };

  /// Count suffix: none for one, "· N times" up to 254, "· 255+ times" once saturated.
  static String countSuffix(int count) => count <= 1
      ? ''
      : count >= 255
      ? ' · 255+ times'
      : ' · $count times';

  String _when() {
    final local = event.date, now = DateTime.now();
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
    return '$prefix${countSuffix(event.count)}';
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
                    Text(_when(), style: time),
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
