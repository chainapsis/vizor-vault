import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/qr/qr_frame.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/features/wallet/widgets/testnet_badge.dart';

import 'device.dart';

/// The native account display has three complete density cycles, with no
/// parity. Erase every acquired matrix, even on a partial or failed read.
class AccountFrames {
  final List<List<QrFrame>> levels = [];
  bool closed = false;

  static Future<AccountFrames> read(Device device, Reply receipt) async {
    if (receipt['frame_count'] != 2 ||
        receipt['repair'] != 0 ||
        !listEquals((receipt['coarser'] as List).cast<int>(), const [4, 8])) {
      throw const DeviceFailure();
    }
    final result = AccountFrames();
    try {
      var absolute = 0;
      for (var density = 0; density < 3; density++) {
        final level = <QrFrame>[];
        result.levels.add(level);
        for (var i = 0; i < (2 << density); i++) {
          final frame = await device.matrix(density, i, absolute++);
          level.add(QrFrame.fromNativeBytes(frame.side, frame.modules));
        }
      }
      return result;
    } catch (_) {
      result.close();
      rethrow;
    }
  }

  void close() {
    closed = true;
    for (final level in levels) {
      for (final frame in level) {
        frame.close();
      }
    }
  }
}

class AccountPage extends StatefulWidget {
  const AccountPage({super.key, required this.display});
  final AccountFrames display;

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  int _density = 0;

  @override
  Widget build(BuildContext context) {
    final display = widget.display;
    final level = display.levels[_density];
    return StepScaffold(
      showBack: false,
      navigationTitle: 'Vault QR code',
      centered: true,
      animateContent: false,
      content: [
        const TestnetBadge(),
        const SizedBox(height: 22),
        QrFramePlayer(
          key: ValueKey(_density),
          frames: level,
          isClosed: () => display.closed,
          label: 'Account QR',
          maxSide: 327,
          quietZoneInPlate: true,
          platePadding: 16,
          showControls: true,
          accountPlayback: true,
          scanHelpOpen: _density > 0,
          onCoarserDensity: _density + 1 < display.levels.length
              ? () => setState(() => _density++)
              : null,
        ),
        const SizedBox(height: 20),
        Text(
          'Scan with Vizor Wallet to connect the public test vault.',
          textAlign: TextAlign.center,
          style: context.type.body.copyWith(color: context.colors.inkSecondary),
        ),
      ],
      actions: [
        VaultButton(label: 'Done', onPressed: () => Navigator.pop(context)),
      ],
    );
  }
}

class AddressPage extends StatefulWidget {
  const AddressPage({super.key, required this.data});
  final Reply data;

  @override
  State<AddressPage> createState() => _AddressPageState();
}

class _AddressPageState extends State<AddressPage> {
  bool _quantum = false;
  final _frames = <QrFrame>[];

  @override
  void initState() {
    super.initState();
    try {
      for (final prefix in ['', 'pq_']) {
        _frames.add(
          QrFrame.fromNativeBytes(
            widget.data['${prefix}side'],
            base64Decode(widget.data['${prefix}modules'] as String),
          ),
        );
      }
    } catch (_) {
      for (final frame in _frames) {
        frame.close();
      }
      rethrow;
    }
  }

  @override
  void dispose() {
    for (final frame in _frames) {
      frame.close();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = _frames[_quantum ? 1 : 0];
    return StepScaffold(
      navigationTitle: 'My address',
      onBack: () => Navigator.pop(context),
      centered: true,
      animateContent: false,
      content: [
        const TestnetBadge(),
        const SizedBox(height: 16),
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: false, label: Text('Shielded')),
            ButtonSegment(value: true, label: Text('Post-quantum')),
          ],
          showSelectedIcon: false,
          selected: {_quantum},
          onSelectionChanged: (value) =>
              setState(() => _quantum = value.single),
        ),
        const SizedBox(height: 18),
        QrFramePlayer(
          key: ValueKey(_quantum),
          frames: [active],
          isClosed: () => active.isClosed,
          label: _quantum ? 'Post-quantum address' : 'Shielded address',
          maxSide: 290,
        ),
        const SizedBox(height: 20),
        Text(
          widget.data[_quantum ? 'pq_address' : 'address'] as String,
          style: context.type.word.copyWith(fontFamily: 'Geist Mono'),
          textAlign: TextAlign.center,
        ),
      ],
      actions: [
        VaultButton(label: 'Done', onPressed: () => Navigator.pop(context)),
      ],
    );
  }
}
