import 'copy/screen_copy.dart';

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../data/account_avatar.dart';
import 'account_avatar_controller.dart';
import 'design_tokens.dart';
import 'task_components.dart';
import 'vault_semantic_ids.dart';

/// Bundled assets decode at their actual display scale, never full source size.
class AccountAvatarImage extends StatelessWidget {
  const AccountAvatarImage({super.key, this.avatar, this.size = 40});
  final AccountAvatar? avatar;
  final double size;
  @override
  Widget build(BuildContext context) {
    final pixels = (size * MediaQuery.devicePixelRatioOf(context)).ceil().clamp(
      1,
      512,
    );
    return ExcludeSemantics(
      child: ClipOval(
        child: Image.asset(
          (avatar ?? AccountAvatar.profile01).assetPath,
          width: size,
          height: size,
          fit: BoxFit.cover,
          cacheWidth: pixels,
          cacheHeight: pixels,
        ),
      ),
    );
  }
}

Future<bool?> showAccountAvatarSheet(
  BuildContext context, {
  required AccountAvatarController controller,
}) => showHazeDetailsSheet<bool>(
  context,
  title: ScreenCopy.profileImage,
  dismissalListenable: controller,
  canDismiss: () => !controller.saving,
  child: Builder(
    builder: (context) => AccountAvatarPicker(
      controller: controller,
      onFinished: (saved) => Navigator.of(context).pop(saved),
    ),
  ),
);

class AccountAvatarPicker extends StatefulWidget {
  const AccountAvatarPicker({
    super.key,
    required this.controller,
    required this.onFinished,
  });
  final AccountAvatarController controller;
  final ValueChanged<bool> onFinished;
  @override
  State<AccountAvatarPicker> createState() => _AccountAvatarPickerState();
}

class _AccountAvatarPickerState extends State<AccountAvatarPicker> {
  AccountAvatar? _draft;
  late int _contextVersion;
  bool _saving = false;
  String? _error;
  bool get _sameContext =>
      widget.controller.allowed &&
      _contextVersion == widget.controller.contextVersion;
  bool get _current =>
      (widget.controller.available || widget.controller.replacementRequired) &&
      _sameContext;
  bool get _busy => _saving || widget.controller.saving;
  @override
  void initState() {
    super.initState();
    _draft = widget.controller.value;
    _contextVersion = widget.controller.contextVersion;
    widget.controller.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  Future<void> _save() async {
    final draft = _draft;
    if (_busy || !_current || draft == null) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.controller.save(draft);
      if (mounted) widget.onFinished(true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = ScreenCopy.profileImageSaveFailed;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_current) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _sameContext
                ? ScreenCopy.profileImageReadFailed
                : ScreenCopy.profileImagesUnavailable,
          ),
          const SizedBox(height: 16),
          if (_sameContext) ...[
            HazeButton(
              label: widget.controller.loading
                  ? ScreenCopy.loadingProfileImage
                  : ScreenCopy.tryAgain,
              onPressed: _busy || widget.controller.loading
                  ? null
                  : widget.controller.load,
            ),
            const SizedBox(height: 12),
          ],
          HazeButton(
            label: ScreenCopy.close,
            semanticsIdentifier: VaultSemanticIds.actionPageClose,
            onPressed: _busy ? null : () => widget.onFinished(false),
          ),
        ],
      );
    }
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.controller.replacementRequired) ...[
          const Text(ScreenCopy.replaceUnavailableProfileMetadata),
          const SizedBox(height: HazeSpacing.md),
        ],
        LayoutBuilder(
          builder: (context, bounds) {
            final wideRows = MediaQuery.textScalerOf(context).scale(14) > 18;
            const gap = 12.0;
            final width = wideRows
                ? bounds.maxWidth
                : (bounds.maxWidth - 2 * gap) / 3;
            return Wrap(
              spacing: gap,
              runSpacing: wideRows ? 8 : 16,
              children: [
                for (final avatar in AccountAvatar.values)
                  SizedBox(
                    width: width,
                    child: _AvatarChoice(
                      avatar: avatar,
                      selected: avatar == _draft,
                      wide: wideRows,
                      size: wideRows
                          ? 56
                          : math.max(24, math.min(88, width - 22)),
                      onTap: _busy
                          ? null
                          : () => setState(() {
                              _draft = avatar;
                              _error = null;
                            }),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: HazeSpacing.lg),
        if (_error != null) ...[
          Semantics(
            liveRegion: true,
            child: Text(_error!, style: TextStyle(color: scheme.error)),
          ),
          const SizedBox(height: 12),
        ],
        HazeButton(
          key: const ValueKey('avatar-save'),
          label: _saving ? ScreenCopy.saving : ScreenCopy.save,
          semanticsIdentifier: VaultSemanticIds.settingsProfileImageSave,
          onPressed: _busy || _draft == null ? null : _save,
        ),
        HazeButton(
          key: const ValueKey('avatar-cancel'),
          label: ScreenCopy.cancel,
          semanticsIdentifier: VaultSemanticIds.settingsProfileImageCancel,
          kind: HazeButtonKind.secondary,
          onPressed: _busy ? null : () => widget.onFinished(false),
        ),
      ],
    );
  }
}

class _AvatarChoice extends StatelessWidget {
  const _AvatarChoice({
    required this.avatar,
    required this.selected,
    required this.wide,
    required this.size,
    this.onTap,
  });
  final AccountAvatar avatar;
  final bool selected, wide;
  final double size;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final image = Stack(
      alignment: Alignment.topRight,
      children: [
        Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected
                  ? scheme.primary
                  : scheme.outlineVariant.withValues(alpha: .35),
              width: 2,
            ),
          ),
          child: AccountAvatarImage(avatar: avatar, size: size),
        ),
        if (selected)
          Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: scheme.primary,
            ),
            child: Icon(Icons.check_rounded, size: 16, color: scheme.onPrimary),
          ),
      ],
    );
    final label = Text(
      avatar.label,
      textAlign: wide ? TextAlign.start : TextAlign.center,
      style: Theme.of(context).textTheme.labelLarge,
    );
    return Semantics(
      identifier: VaultSemanticIds.settingsProfileImageOption(avatar.id),
      selected: selected,
      button: true,
      label: avatar.label,
      enabled: onTap != null,
      onTap: onTap,
      child: ExcludeSemantics(
        child: InkWell(
          key: ValueKey('avatar-choice-${avatar.id}'),
          onTap: onTap,
          borderRadius: BorderRadius.circular(HazeRadii.surface),
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: wide
                ? Row(
                    children: [
                      image,
                      const SizedBox(width: 16),
                      Expanded(child: label),
                    ],
                  )
                : Column(children: [image, const SizedBox(height: 8), label]),
          ),
        ),
      ),
    );
  }
}
