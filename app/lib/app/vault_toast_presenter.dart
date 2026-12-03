import 'package:material_ui/material_ui.dart';

import '../core/design/widgets/vault_toast.dart';
import 'app_controller.dart';
import 'appearance/app_appearance_controller.dart';

/// Observes existing outcome codes without clearing or acknowledging them.
/// Safety panels and native owners keep their original state and lifetime.
class VaultToastPresenter extends StatefulWidget {
  const VaultToastPresenter({
    super.key,
    required this.controller,
    required this.child,
  });
  final AppController controller;
  final Widget child;

  @override
  State<VaultToastPresenter> createState() => _VaultToastPresenterState();
}

enum _Source {
  passphrase,
  credential,
  phrase,
  account,
  retirement,
  experimental,
  request,
  address,
  scan,
  appearance,
}

class _VaultToastPresenterState extends State<VaultToastPresenter> {
  AppAppearanceController? _appearance;
  final _seen = <_Source, Enum?>{};
  final _changed = <_Source, ({Enum? code, AppSection section})>{};
  final _dismiss = <_Source, VoidCallback>{};
  bool _scheduled = false;

  Map<_Source, Enum?> get _codes {
    final c = widget.controller;
    return {
      _Source.passphrase: c.passphraseMessage,
      _Source.credential: c.walletSecurityMessage,
      _Source.phrase: c.phraseMessage,
      _Source.account: c.accountMessage,
      _Source.retirement: c.retirementMessage,
      _Source.experimental: c.oneTimeAddressVerification.message?.code,
      _Source.request: c.requests.message?.code,
      _Source.address: c.addresses.message?.code,
      _Source.scan: c.unified.message?.code,
      _Source.appearance: _appearance?.message,
    };
  }

  @override
  void initState() {
    super.initState();
    _seen.addAll(_codes);
    widget.controller.addListener(_observe);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final appearance = AppAppearanceScope.maybeOf(context);
    if (!identical(appearance, _appearance)) {
      _appearance?.removeListener(_observe);
      _appearance = appearance;
      _seen[_Source.appearance] = appearance?.message;
      appearance?.addListener(_observe);
    }
  }

  @override
  void didUpdateWidget(covariant VaultToastPresenter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_observe);
      widget.controller.addListener(_observe);
      _changed.clear();
      for (final dismiss in _dismiss.values) {
        dismiss();
      }
      _dismiss.clear();
      _seen
        ..clear()
        ..addAll(_codes);
    }
  }

  void _observe() {
    for (final entry in _codes.entries) {
      if (_seen[entry.key] == entry.value) continue;
      _seen[entry.key] = entry.value;
      // Keep only the settled code if one operation notifies several times in
      // the same frame (for example, an unconfirmed signed-response close).
      _changed.remove(entry.key);
      _changed[entry.key] = (
        code: entry.value,
        section: widget.controller.section,
      );
    }
    if (_scheduled || _changed.isEmpty) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      // A terminal native result can precede its required presentation read.
      // Keep that settled result until the controller finishes the same return;
      // the existing owner/epoch still decides whether that return is valid.
      if (widget.controller.busy) return;
      final changes = Map<_Source, ({Enum? code, AppSection section})>.of(
        _changed,
      );
      _changed.clear();
      for (final entry in changes.entries) {
        _dismiss.remove(entry.key)?.call();
        if (entry.value.section != widget.controller.section) continue;
        if (entry.value.code case final code?) {
          final dismiss = showVaultToast(context, code);
          if (dismiss != null) _dismiss[entry.key] = dismiss;
        }
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_observe);
    _appearance?.removeListener(_observe);
    // The host is retired with this presenter; never restart an exit animation
    // from a disposed wallet context.
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
