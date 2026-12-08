import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../app/app_privacy_host.dart';
import '../../../app/privacy_cover_controller.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/secret_text_field.dart';
import '../../../core/design/widgets/retired_secret_field.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/native/secret_payload.dart';
import '../native/extra_word_contract.dart';
import '../state/extra_word_route_controller.dart';

class ExtraWordScreen extends StatefulWidget {
  const ExtraWordScreen({super.key, required this.controller});
  final ExtraWordRouteController controller;
  @override
  State<ExtraWordScreen> createState() => _ExtraWordScreenState();

  static Widget frame(
    BuildContext context,
    ExtraWordRouteController controller,
    List<Widget> fields, {
    VoidCallback? submit,
    bool warning = false,
    bool tooLong = false,
  }) => _ExtraWordScreenState.frame(
    context,
    controller,
    fields,
    submit: submit,
    warning: warning,
    tooLong: tooLong,
  );
}

class _ExtraWordScreenState extends State<ExtraWordScreen>
    with WidgetsBindingObserver {
  PrivacyCoverController? _privacy;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      widget.controller.clearSubmittedLengths();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final privacy = AppPrivacyScope.maybeOf(context);
    if (!identical(privacy, _privacy)) {
      _privacy?.removeListener(_privacyChanged);
      _privacy = privacy;
      privacy?.addListener(_privacyChanged);
    }
    _privacyChanged();
  }

  void _privacyChanged() {
    if (_privacy?.covered == true) widget.controller.clearSubmittedLengths();
    if (_privacy?.covered == false) widget.controller.admit();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.clearSubmittedLengths(notify: false);
    _privacy?.removeListener(_privacyChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) => widget.controller.inputEnabled
        ? _ExtraWordForm(
            key: ValueKey(widget.controller.revision),
            controller: widget.controller,
          )
        : frame(context, widget.controller, [
            VaultRetiredSecretField(
              label: 'Extra word',
              obscuredLength: widget.controller.submittedLength,
            ),
            const SizedBox(height: 10),
            VaultRetiredSecretField(
              label: 'Confirm extra word',
              obscuredLength: widget.controller.submittedConfirmationLength,
            ),
          ]),
  );

  static Widget frame(
    BuildContext context,
    ExtraWordRouteController controller,
    List<Widget> fields, {
    VoidCallback? submit,
    bool warning = false,
    bool tooLong = false,
  }) {
    final checking = controller.phase == ExtraWordPhase.checking;
    final message = tooLong
        ? 'This extra word is too long. Enter a shorter one.'
        : switch (controller.feedback) {
            ExtraWordFeedback.none => null,
            ExtraWordFeedback.mismatch =>
              'The entries do not match. Enter the extra word again.',
            ExtraWordFeedback.invalid =>
              'This extra word cannot be used. Enter it again.',
            ExtraWordFeedback.limit =>
              'This extra word is too long. Enter a shorter one.',
          };
    return Semantics(
      identifier: 'vault.screen.extra_word',
      container: true,
      explicitChildNodes: true,
      child: StepScaffold(
        animateContent: !checking,
        handlesSystemBack: false,
        navigationTitle: 'Open hidden vault',
        onBack: () => unawaited(controller.cancel()),
        backFenced: checking,
        content: [
          Text(
            "Your 24 words plus an extra word open a hidden vault. The extra word isn't stored, and a typo opens an empty vault.",
            style: context.type.body.copyWith(
              color: context.colors.inkSecondary,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 28),
          ...fields,
          if (warning) ...[
            const SizedBox(height: 12),
            Text(
              'The extra word has a space at the start or end, or two spaces in a row. Spaces are part of the extra word.',
              style: context.type.callout,
            ),
          ],
          if (message != null) ...[
            const SizedBox(height: 12),
            Semantics(
              liveRegion: true,
              child: Text(
                message,
                style: context.type.callout.copyWith(
                  color: context.colors.danger,
                ),
              ),
            ),
          ],
        ],
        actions: [
          VaultButton(
            identifier: 'vault.extraWord.submit',
            label: 'Open',
            onPressed: submit,
            icon: checking
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : null,
          ),
        ],
      ),
    );
  }
}

/// Exists only after native admission. Each retry owns fresh input objects.
class _ExtraWordForm extends StatefulWidget {
  const _ExtraWordForm({super.key, required this.controller});
  final ExtraWordRouteController controller;
  @override
  State<_ExtraWordForm> createState() => _ExtraWordFormState();
}

class _ExtraWordFormState extends State<_ExtraWordForm> {
  final _first = VaultPasswordController.extraWord();
  final _confirmation = VaultPasswordController.extraWord();
  final _firstFocus = FocusNode();
  final _confirmationFocus = FocusNode();
  late final VoidCallback _unregister;
  bool _retired = false;
  bool get _canSubmit =>
      !_retired &&
      widget.controller.inputEnabled &&
      !_first.isEmpty &&
      !_confirmation.isEmpty &&
      !_first.isComposing &&
      !_confirmation.isComposing &&
      _first.extraWordWithinLimit &&
      _confirmation.extraWordWithinLimit &&
      _first.matches(_confirmation);

  @override
  void initState() {
    super.initState();
    _unregister = widget.controller.registerInputRetirement(
      widget.controller.revision,
      _retire,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_retired && widget.controller.inputEnabled) {
        _firstFocus.requestFocus();
      }
    });
  }

  void _retire() {
    if (_retired) return;
    _retired = true;
    _first.retire();
    _confirmation.retire();
    _firstFocus.unfocus();
    _confirmationFocus.unfocus();
  }

  void _submit() {
    if (!_canSubmit) return;
    widget.controller.retainSubmittedLengths(
      _first.length,
      _confirmation.length,
    );
    Uint8List? first, second;
    try {
      first = _first.takeBytes();
      second = _confirmation.takeBytes();
      final payload = ExtraWordPayload(first, second);
      first = second = null;
      unawaited(widget.controller.submit(payload));
    } catch (_) {
      widget.controller.clearSubmittedLengths();
      rethrow;
    } finally {
      first?.fillRange(0, first.length, 0);
      second?.fillRange(0, second.length, 0);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_first, _confirmation]),
    builder: (context, _) => ExtraWordScreen.frame(
      context,
      widget.controller,
      [
        VaultSecretTextField(
          label: 'Extra word',
          identifier: 'vault.extraWord.primary',
          showPasswordSuggestions: false,
          controller: _first,
          enabled: !_retired,
          focusNode: _firstFocus,
          textInputAction: TextInputAction.next,
          onSubmitted: () => _confirmationFocus.requestFocus(),
        ),
        const SizedBox(height: 10),
        VaultSecretTextField(
          label: 'Confirm extra word',
          identifier: 'vault.extraWord.confirmation',
          showPasswordSuggestions: false,
          controller: _confirmation,
          enabled: !_retired,
          focusNode: _confirmationFocus,
          onSubmitted: _submit,
        ),
      ],
      submit: _canSubmit ? _submit : null,
      warning: !_retired && _first.hasSpaceWarning,
      tooLong:
          !_retired &&
          (!_first.extraWordWithinLimit || !_confirmation.extraWordWithinLimit),
    ),
  );

  @override
  void dispose() {
    _unregister();
    _retire();
    _first.dispose();
    _confirmation.dispose();
    _firstFocus.dispose();
    _confirmationFocus.dispose();
    super.dispose();
  }
}
