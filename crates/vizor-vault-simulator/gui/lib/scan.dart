import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/qr/response_limits.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';

import 'device.dart';

typedef Scanned = ({Reply review, int expected});

const _cases = [
  ('base-ordinary-ironwood', 'Send payment', VaultIcons.arrowForward),
  (
    'base-owned-sapling-ironwood',
    'Move to my Sapling address',
    VaultIcons.wallet,
  ),
  (
    'base-external-sapling-ironwood',
    'Send to a Sapling address',
    VaultIcons.arrowForward,
  ),
  ('voting-single', 'Delegate voting power', VaultIcons.sign),
  ('voting-multi', 'Delegate multiple votes', VaultIcons.layers),
  ('pq16', 'Post-quantum payment', VaultIcons.shield),
];

/// Treat the file only as a list of camera observations. Never deserialize
/// supplied review text, authorization, bindings, commands or outgoing frames.
List<Uint8List> parseFrames(Uint8List bytes) {
  final frames = <Uint8List>[];
  try {
    if (bytes.isEmpty || bytes.length > 4 * 1024 * 1024) {
      throw const FormatException();
    }
    final value = jsonDecode(utf8.decode(bytes));
    final input = value is Map ? value['frames'] : value;
    if (input is! List ||
        input.isEmpty ||
        input.length > ResponseLimits.requestUniqueFragments) {
      throw const FormatException();
    }
    for (final frame in input) {
      if (frame is! List ||
          frame.isEmpty ||
          frame.length > maxFrameBytes ||
          !frame.every((v) => v is int && v >= 0 && v <= 255)) {
        throw const FormatException();
      }
      frames.add(Uint8List.fromList(frame.cast<int>()));
    }
    return frames;
  } catch (_) {
    eraseFrames(frames);
    throw const FormatException();
  } finally {
    bytes.fillRange(0, bytes.length, 0);
  }
}

void eraseFrames(List<Uint8List> frames) {
  for (final bytes in frames) {
    bytes.fillRange(0, bytes.length, 0);
  }
}

class ScanPage extends StatefulWidget {
  const ScanPage({super.key, required this.device});
  final Device device;
  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  static const _requests = MethodChannel('vault.simulator/request');
  bool _loading = false;
  bool _started = false;
  bool _cancelled = false;
  String? _notice;
  UnifiedScanProgress? _progress;

  Future<void> _load([String? demo]) async {
    if (_loading || _cancelled) return;
    setState(() {
      _loading = true;
      _notice = null;
    });
    List<Uint8List> frames = [];
    try {
      final bytes = demo == null
          ? await _requests.invokeMethod<Uint8List>('pick')
          : Uint8List.fromList(
              (await rootBundle.load('assets/requests/$demo.json')).buffer
                  .asUint8List(),
            );
      if (bytes == null) return;
      frames = parseFrames(bytes);
      for (final frame in frames) {
        if (!mounted || _cancelled) return;
        _started = true;
        final reply = await widget.device.feed(frame);
        if (!mounted || _cancelled) return;
        if (reply['event'] == 'reviewed') {
          Navigator.pop<Scanned>(context, (
            review: reply,
            expected: _progress?.expectedFragments ?? 1,
          ));
          return;
        }
        final progress = UnifiedScanProgress.fromNative({
          'uniqueFragments': reply['unique'],
          'expectedFragments': reply['expected'],
        });
        setState(() => _progress = progress);
        // Pace the public demo like a short camera sweep. Never synthesize
        // progress or completion from the number of entries in a file.
        if (demo != null) {
          await Future<void>.delayed(const Duration(milliseconds: 85));
        }
      }
      _notice = 'More frames needed. Open the next file for this request.';
    } on DeviceFailure catch (error) {
      _notice = error.message;
    } catch (_) {
      _notice = 'Choose one request JSON file or PNGs with one QR code each.';
    } finally {
      eraseFrames(frames);
      if (mounted && !_cancelled) setState(() => _loading = false);
    }
  }

  Future<void> _back() async {
    if (_cancelled) return;
    setState(() => _cancelled = true);
    try {
      if (_started) await widget.device.cancel();
    } on DeviceFailure {
      // A terminal native refusal also closes the device. The home route
      // observes the closure and returns to a fresh unlock prompt.
      await widget.device.close();
    } finally {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final progress = _progress;
    final ended = widget.device.closed;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _back();
      },
      child: StepScaffold(
        onBack: _back,
        title: 'Scan request',
        subtitle:
            'Choose QR screenshots, a JSON file or a public Testnet example.',
        content: [
          if (progress != null && !ended) ...[
            Text(
              'Received ${progress.uniqueFragments} of ${progress.expectedFragments} fragments',
              textAlign: TextAlign.center,
              style: context.type.headline,
            ),
            const SizedBox(height: 16),
            LinearProgressIndicator(
              value: progress.uniqueFragments / progress.expectedFragments,
            ),
            const SizedBox(height: 20),
          ],
          if (_notice != null) ...[
            Text(
              _notice!,
              style: context.type.body.copyWith(
                color: ended
                    ? context.colors.danger
                    : context.colors.inkSecondary,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
          ],
          if (progress == null && !ended) ...[
            const SectionLabel('Sample requests'),
            GroupCard(
              children: [
                for (final (name, title, icon) in _cases)
                  Material(
                    type: MaterialType.transparency,
                    child: ListTile(
                      title: Text(title, style: context.type.callout),
                      leading: Icon(icon, color: context.colors.ink),
                      trailing: Icon(
                        VaultIcons.chevronRight,
                        size: 17,
                        color: context.colors.inkTertiary,
                      ),
                      onTap: _loading ? null : () => _load(name),
                    ),
                  ),
              ],
            ),
          ],
        ],
        actions: [
          if (!ended)
            VaultButton(
              label: progress == null
                  ? 'Open request file'
                  : 'Open more frames',
              icon: const Icon(VaultIcons.scan),
              busy: _loading,
              onPressed: _loading ? null : _load,
            ),
          if (_started || _loading || ended)
            VaultButton.secondary(
              label: ended ? 'Close' : 'Cancel scan',
              onPressed: _cancelled ? null : _back,
            ),
        ],
      ),
    );
  }
}
