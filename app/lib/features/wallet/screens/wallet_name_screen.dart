import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../../../app/app_controller.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/haptics.dart';
import '../../../core/design/motion/swap.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/design_tokens.dart' show VaultMotion;
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/native/native_client.dart' show NativeFailure;
import '../native/account_avatar_client.dart';
import '../state/account_display_name_controller.dart';
import 'account_avatar_picker.dart';

// UIKit needs range edits for its keyboard. Keep the name out of Flutter's
// selection handles, toolbar and accessibility clipboard actions.
class _NameSelectionControls extends EmptyTextSelectionControls {
  @override
  bool canCopy(TextSelectionDelegate delegate) => false;
  @override
  bool canCut(TextSelectionDelegate delegate) => false;
  @override
  bool canPaste(TextSelectionDelegate delegate) => false;
  @override
  bool canSelectAll(TextSelectionDelegate delegate) => false;
}

/// Names the already committed wallet in the current native selection.
class WalletNamePage extends StatefulWidget {
  const WalletNamePage({super.key, required this.controller});
  final AppController controller;

  @override
  State<WalletNamePage> createState() => _WalletNamePageState();
}

class _WalletNamePageState extends State<WalletNamePage> {
  late final _name = TextEditingController(
    text:
        widget.controller.accountDisplayName.customLabel ??
        widget.controller.homeWalletName,
  );
  final _focus = FocusNode();
  final _selectionControls = _NameSelectionControls();
  bool get _ios => defaultTargetPlatform == TargetPlatform.iOS;

  late final _initialName = _name.text;
  late AccountAvatar _avatar =
      widget.controller.accountAvatar ?? AccountAvatar.profile01;
  late final _initialAvatar = _avatar;
  late final _epoch = widget.controller.walletPresentationEpoch;
  late final _nameEdit = widget.controller.accountNames.canBeginEdit
      ? widget.controller.accountNames.beginEdit()
      : null;
  late final _avatarEdit = widget.controller.canEditAccountAvatar
      ? widget.controller.accountAvatars.beginEdit()
      : null;
  bool _saving = false;
  String? _nameError;
  String? _error;
  bool _pictureChosen = false;
  bool get _valid => _name.text.trim().isNotEmpty;
  bool get _nameChanged => _name.text != _initialName;
  bool get _pictureChanged =>
      _pictureChosen &&
      (_avatar != _initialAvatar ||
          widget.controller.accountAvatars.replacementRequired);

  bool get _current =>
      mounted &&
      widget.controller.hasLockedVault &&
      _epoch == widget.controller.walletPresentationEpoch;

  @override
  void initState() {
    super.initState();
    // Bind at route creation, before any asynchronous write or selection switch.
    _initialName;
    _initialAvatar;
    _epoch;
    _nameEdit;
    _avatarEdit;
    if (_ios) _name.addListener(_selectionChanged);
    widget.controller.accountAvatars.addListener(_avatarChanged);
  }

  void _selectionChanged() {
    if (_name.selection.isCollapsed) return;
    // The Korean keyboard selects, deletes and reinserts in one edit. Sending
    // a correction mid-edit would reset the IME. Only clear a lasting range.
    WidgetsBinding.instance.scheduleFrameCallback((_) {
      if (!mounted ||
          _name.selection.isCollapsed ||
          !_name.value.composing.isCollapsed) {
        return;
      }
      _name.selection = TextSelection.collapsed(
        offset: _name.selection.extentOffset,
      );
    });
  }

  Widget _protectClipboard(Widget field) {
    if (!_ios) return field;
    return Theme(
      data: Theme.of(context).copyWith(
        textSelectionTheme: const TextSelectionThemeData(
          selectionColor: Color(0x00000000),
        ),
      ),
      child: Actions(
        actions: {
          CopySelectionTextIntent: DoNothingAction(),
          PasteTextIntent: DoNothingAction(),
          SelectAllTextIntent: DoNothingAction(),
        },
        child: field,
      ),
    );
  }

  void _avatarChanged() {
    if (!mounted) return;
    if (!_pictureChosen) {
      _avatar = widget.controller.accountAvatar ?? AccountAvatar.profile01;
    }
    setState(() {});
  }

  @override
  void dispose() {
    widget.controller.accountAvatars.removeListener(_avatarChanged);
    _name.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final controller = widget.controller;
    if (!_current || _saving || !_valid || controller.busy) return;
    setState(() {
      _saving = true;
      _nameError = null;
      _error = null;
    });
    var writingPicture = false;
    try {
      final input = _name.text;
      final nameChanged = _nameChanged;
      final pictureChanged = _pictureChanged;
      final avatar = _avatar;
      if (nameChanged) {
        final edit = _nameEdit;
        if (edit == null) {
          throw StateError('The wallet name edit was not bound');
        }
        if (pictureChanged) {
          // One native write advances selection once. A second write using
          // the avatar editor captured on entry would already be stale.
          await controller.accountNames.saveLocalProfile(
            input,
            edit: edit,
            avatarId: avatar.id,
          );
        } else {
          await controller.accountNames.saveLocalInput(input, edit: edit);
        }
        if (_current && !controller.accountNameAvailable) {
          await controller.refreshAccountName();
        }
      }
      if (!_current) return;
      if (pictureChanged && nameChanged) {
        await controller.refreshAccountAvatar();
      } else if (pictureChanged) {
        writingPicture = true;
        final edit = _avatarEdit;
        if (edit == null) throw StateError('The picture edit was not bound');
        await edit(avatar);
      }
      if (!mounted || !_current) return;
      _focus.unfocus();
      Navigator.of(context).pop();
    } catch (error) {
      if (_current) {
        setState(() {
          if (writingPicture) {
            _error = ScreenCopy.profileImageSaveFailed;
            return;
          }
          _nameError = switch (error) {
            FormatException(message: AccountDisplayName.tooLongFormatError) =>
              'This name is too long. Try a shorter name.',
            FormatException(message: AccountDisplayName.invalidFormatError) ||
            NativeFailure(
              code: 'invalid_account_display_name',
            ) => 'Choose a different vault name.',
            _ => null,
          };
          if (_nameError == null) {
            _error = 'Name or picture could not be saved.';
          }
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final avatars = widget.controller.accountAvatars;
    final canPickPicture =
        _avatarEdit != null &&
        !avatars.loading &&
        (avatars.available || avatars.replacementRequired);
    final nameStyle = t.title.copyWith(
      color: c.onDarkCard,
      fontSize: 24,
      height: 30 / 24,
      fontWeight: FontWeight.w600,
      letterSpacing: -.4,
    );
    final page = StepScaffold(
      backFenced: _saving,
      onBack: () {
        if (!_saving) Navigator.of(context).pop();
      },
      title: 'Name and picture',
      content: [
        TextFieldTapRegion(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _focus.requestFocus,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: c.darkCard,
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(28),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 40,
                ),
                child: Column(
                  children: [
                    SizedBox.square(
                      dimension: 72,
                      child: Swap(
                        scale: .9,
                        child: AccountAvatarImage(
                          key: ValueKey(_avatar),
                          avatar: _avatar,
                          size: 72,
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    VaultIdentifiedSemantics(
                      identifier: VaultSemanticIds.settingsNameInput,
                      child: StepFieldReveal(
                        focus: _focus,
                        child: _protectClipboard(
                          TextField(
                            controller: _name,
                            focusNode: _focus,
                            autocorrect: false,
                            enableSuggestions: false,
                            enableIMEPersonalizedLearning: false,
                            smartQuotesType: SmartQuotesType.disabled,
                            smartDashesType: SmartDashesType.disabled,
                            spellCheckConfiguration:
                                const SpellCheckConfiguration.disabled(),
                            autofillHints: null,
                            // Flutter iOS drops UIKit replacement ranges when disabled.
                            enableInteractiveSelection: _ios,
                            selectionControls: _ios ? _selectionControls : null,
                            contextMenuBuilder: null,
                            textAlign: TextAlign.center,
                            textInputAction: TextInputAction.done,
                            textCapitalization: TextCapitalization.none,
                            onChanged: (_) {
                              if (_nameError != null) {
                                setState(() => _nameError = null);
                              }
                            },
                            onSubmitted: (_) => unawaited(_save()),
                            style: nameStyle,
                            cursorColor: c.onDarkCard,
                            decoration: InputDecoration(
                              isDense: true,
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              filled: false,
                              contentPadding: EdgeInsets.zero,
                              hintText: 'Vault name',
                              hintStyle: nameStyle.copyWith(
                                color: c.onDarkCard.withValues(alpha: .6),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (_nameError case final message?)
          Note(message, tone: NoteTone.warn)
        else
          Center(
            child: BalancedText(
              ScreenCopy.walletNameVisibility,
              textAlign: TextAlign.center,
              style: t.callout.copyWith(color: c.inkSecondary),
            ),
          ),
        const SizedBox(height: 32),
        const SectionLabel('Picture'),
        if (avatars.replacementRequired)
          const Note(ScreenCopy.replaceUnavailableProfileMetadata)
        else if (!avatars.available && !avatars.loading)
          const Note(ScreenCopy.profileImageReadFailed),
        DecoratedBox(
          decoration: ShapeDecoration(
            color: c.surface,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(VaultRadius.card),
            ),
            shadows: VaultShadows.raised(c),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: LayoutBuilder(
              builder: (context, box) {
                final cell = ((box.maxWidth - 32) / 5).floorToDouble();
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (i, picture) in AccountAvatar.values.indexed)
                      Pressable(
                        identifier: VaultSemanticIds.settingsProfileImageOption(
                          picture.id,
                        ),
                        selected:
                            picture == _avatar &&
                            (avatars.available || _pictureChosen),
                        semanticLabel: 'Picture ${i + 1}',
                        scale: .92,
                        onPressed: _saving || !canPickPicture
                            ? null
                            : () {
                                if (picture == _avatar &&
                                    (avatars.available || _pictureChosen)) {
                                  return;
                                }
                                Haptics.pick();
                                setState(() {
                                  _avatar = picture;
                                  _pictureChosen = true;
                                  _error = null;
                                });
                              },
                        child: AnimatedContainer(
                          duration: VaultMotion.reduced(context)
                              ? Duration.zero
                              : VaultMotion.quick,
                          curve: VaultMotion.easeOut,
                          width: cell,
                          height: cell,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color:
                                  picture == _avatar &&
                                      (avatars.available || _pictureChosen)
                                  ? c.ink
                                  : c.surface,
                              width: 3,
                            ),
                          ),
                          child: AccountAvatarImage(
                            avatar: picture,
                            size: cell - 12,
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
        if (_error case final message?)
          Semantics(
            liveRegion: true,
            child: Note(message, tone: NoteTone.warn),
          ),
      ],
      actions: [
        ListenableBuilder(
          listenable: _name,
          builder: (context, _) => VaultButton(
            label: !avatars.available && !avatars.replacementRequired
                ? 'Try again'
                : 'Save',
            identifier: VaultSemanticIds.settingsNameSave,
            onPressed: _saving || avatars.loading
                ? null
                : !avatars.available && !avatars.replacementRequired
                ? widget.controller.refreshAccountAvatar
                : !_valid
                ? null
                : _save,
          ),
        ),
      ],
    );
    return VaultTaskFrame(
      backgroundColor: c.canvas,
      // Reserve the title bar, Save dock and space for the name field.
      minimum: VaultTaskMinimum.withContent(context, 76),
      child: page,
    );
  }
}
