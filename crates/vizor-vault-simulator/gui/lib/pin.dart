import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_heading_layout.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_pin_layout.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'device.dart';

/// A cancelled prompt sends nothing. In particular, opening the review or
/// dismissing this route is insufficient to authorize a signing operation.
Future<T?> confirm<T extends Object>(
  BuildContext context,
  String title,
  Future<T> Function(Uint8List pin) submit, {
  bool signing = false,
  String? amount,
}) async {
  Object? failure;
  final result = await Navigator.of(context).push<T>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (route) => PinPage(
        title: title,
        signing: signing,
        amount: amount,
        onSubmit: (pin) async {
          T? result;
          try {
            result = await submit(pin);
          } catch (error) {
            failure = error;
          }
          if (route.mounted && ModalRoute.of(route)?.isCurrent == true) {
            Navigator.pop(route, result);
          }
        },
      ),
    ),
  );
  if (failure != null) throw failure!;
  return result;
}

class PinPage extends StatefulWidget {
  const PinPage({
    super.key,
    this.title,
    this.notice,
    this.signing = false,
    this.amount,
    required this.onSubmit,
  });
  final bool signing;
  final String? amount;
  final String? title;
  final String? notice;
  final Future<void> Function(Uint8List pin) onSubmit;
  @override
  State<PinPage> createState() => _PinPageState();
}

class _PinPageState extends State<PinPage> with WidgetsBindingObserver {
  final _pin = Uint8List(6);
  int _length = 0;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _length > 0 && !_busy) {
      setState(_clear);
    }
  }

  void _clear() {
    _pin.fillRange(0, _pin.length, 0);
    _length = 0;
  }

  Future<void> _digit(int digit) async {
    if (_busy || digit < 0 || digit > 9) return;
    setState(() {
      _error = null;
      _pin[_length++] = 48 + digit;
      _busy = _length == _pin.length;
    });
    if (!_busy) return;
    try {
      await widget.onSubmit(_pin);
    } catch (failure) {
      _error = failure is DeviceFailure
          ? failure.message
          : 'Could not start the test vault.';
    } finally {
      _clear();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final unlock = widget.title == null;
    final notice = _error ?? (unlock && _length == 0 ? widget.notice : null);
    return PopScope(
      canPop: !_busy && !unlock,
      child: StepScaffold(
        showBack: !unlock && !_busy,
        handlesSystemBack: false,
        onBack: () => Navigator.pop(context),
        body: CredentialPinLayout(
          unlock: unlock,
          heading: (context, width) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const VaultLogoMetal(size: VaultLogoMetal.promptSize),
              const SizedBox(height: 24),
              if (widget.signing)
                CredentialSigningHeading(
                  instruction: 'Enter your test vault PIN',
                  headline: widget.title!,
                  amountDisplay: widget.amount,
                  availableWidth: width,
                )
              else ...[
                CredentialTitle(
                  widget.title ?? 'Vizor Vault',
                  availableWidth: width,
                ),
                const SizedBox(height: 10),
                Text(
                  unlock
                      ? 'Unlock the public Testnet vault'
                      : 'Enter your test vault PIN',
                  textAlign: TextAlign.center,
                  style: context.type.body.copyWith(
                    color: context.colors.inkSecondary,
                  ),
                ),
              ],
            ],
          ),
          dots: VaultPinDots(length: _length, error: notice != null),
          status: _busy
              ? const SizedBox.square(
                  dimension: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(
                  notice ?? '',
                  textAlign: TextAlign.center,
                  style: context.type.footnote.copyWith(
                    color: context.colors.danger,
                  ),
                ),
          statusExtent: (_, _) => 48,
          keypad: VaultPinKeypad(
            autofocus: true,
            enabled: !_busy,
            canDelete: _length > 0,
            onDigit: _digit,
            onDelete: () {
              if (_length > 0 && !_busy) setState(() => _pin[--_length] = 0);
            },
          ),
          switches: [
            SizedBox(
              height: 44,
              child: Center(
                child: Text(
                  unlock
                      ? 'Simulator PIN  ·  012345'
                      : 'Public test vault  ·  Testnet',
                  style: context.type.footnote.copyWith(
                    color: context.colors.inkSecondary,
                  ),
                ),
              ),
            ),
          ],
          switchExtent: (_, _) => 44,
        ),
      ),
    );
  }
}
