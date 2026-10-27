import 'copy/screen_copy.dart';

import 'dart:async';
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

  static int _decodePixels(double size, double pixelRatio) =>
      (size * pixelRatio).ceil().clamp(1, 512);

  @override
  Widget build(BuildContext context) {
    final pixels = _decodePixels(size, MediaQuery.devicePixelRatioOf(context));
    return ExcludeSemantics(
      child: ClipOval(
        child: Image.asset(
          (avatar ?? AccountAvatar.profile01).assetPath,
          width: size,
          height: size,
          fit: BoxFit.cover,
          cacheWidth: pixels,
          cacheHeight: pixels,
          gaplessPlayback: true,
        ),
      ),
    );
  }
}

Future<bool?> showAccountAvatarSheet(
  BuildContext context, {
  required AccountAvatarController controller,
}) async {
  final entry = _AvatarSheetDismissalEntry(!controller.saving);
  ModalRoute<bool>? route;
  void updateDismissal() => entry.canPopNotifier.value = !controller.saving;
  controller.addListener(updateDismissal);
  try {
    return await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      enableDrag: false,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      constraints: const BoxConstraints(maxWidth: HazeSizing.contentWidth),
      builder: (context) {
        if (route == null) {
          route = ModalRoute.of<bool>(context);
          route?.registerPopEntry(entry);
        }
        return ValueListenableBuilder<bool>(
          valueListenable: entry.canPopNotifier,
          builder: (context, dismissible, _) => PopScope(
            canPop: dismissible,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                HazeSpacing.md,
                0,
                HazeSpacing.md,
                math.max(
                      MediaQuery.viewPaddingOf(context).bottom,
                      MediaQuery.viewInsetsOf(context).bottom,
                    ) +
                    HazeSpacing.md,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .85,
                ),
                child: Material(
                  key: const ValueKey('avatar-sheet-surface'),
                  color: Theme.of(context).scaffoldBackgroundColor,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(HazeRadii.surface),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(HazeSpacing.md),
                    child: AccountAvatarPicker(
                      controller: controller,
                      onClose: () => Navigator.of(context).pop(),
                      onFinished: (saved) => Navigator.of(context).pop(saved),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  } finally {
    controller.removeListener(updateDismissal);
    route?.unregisterPopEntry(entry);
    entry.canPopNotifier.dispose();
  }
}

// Fence Back/barrier dismissal synchronously, before the next painted frame.
class _AvatarSheetDismissalEntry extends PopEntry<bool> {
  _AvatarSheetDismissalEntry(bool initial)
    : canPopNotifier = ValueNotifier(initial);
  @override
  final ValueNotifier<bool> canPopNotifier;
}

class AccountAvatarPicker extends StatefulWidget {
  const AccountAvatarPicker({
    super.key,
    required this.controller,
    required this.onFinished,
    this.onClose,
  });
  final AccountAvatarController controller;
  final ValueChanged<bool> onFinished;
  final VoidCallback? onClose;
  @override
  State<AccountAvatarPicker> createState() => _AccountAvatarPickerState();
}

class _AccountAvatarPickerState extends State<AccountAvatarPicker> {
  AccountAvatar? _draft;
  late int _contextVersion;
  bool _saving = false;
  String? _error;
  double? _cachedPixelRatio;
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

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    if (_cachedPixelRatio == pixelRatio) return;
    _cachedPixelRatio = pixelRatio;
    for (final avatar in AccountAvatar.values) {
      for (final size in const [56.0, 72.0]) {
        final pixels = AccountAvatarImage._decodePixels(size, pixelRatio);
        unawaited(
          precacheImage(
            ResizeImage.resizeIfNeeded(
              pixels,
              pixels,
              AssetImage(avatar.assetPath),
            ),
            context,
          ),
        );
      }
    }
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
    final theme = Theme.of(context);
    const shape = WidgetStatePropertyAll<OutlinedBorder>(StadiumBorder());
    return Theme(
      data: theme.copyWith(
        filledButtonTheme: FilledButtonThemeData(
          style: (theme.filledButtonTheme.style ?? const ButtonStyle())
              .copyWith(shape: shape),
        ),
        textButtonTheme: TextButtonThemeData(
          style: (theme.textButtonTheme.style ?? const ButtonStyle()).copyWith(
            shape: shape,
          ),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Stack(
            children: [
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_current && _draft != null) ...[
                        AccountAvatarImage(
                          key: const ValueKey('avatar-preview'),
                          avatar: _draft,
                          size: 72,
                        ),
                        const SizedBox(height: HazeSpacing.md),
                      ],
                      Text(
                        ScreenCopy.profileImage,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleLarge,
                      ),
                    ],
                  ),
                ),
              ),
              Align(
                alignment: Alignment.topRight,
                child: Semantics(
                  identifier: VaultSemanticIds.actionClose,
                  child: IconButton(
                    tooltip: ScreenCopy.close,
                    onPressed: _busy
                        ? null
                        : widget.onClose ?? () => widget.onFinished(false),
                    style: IconButton.styleFrom(
                      backgroundColor:
                          theme.colorScheme.surfaceContainerHighest,
                      shape: const StadiumBorder(),
                      minimumSize: const Size.square(32),
                      maximumSize: const Size.square(32),
                      padding: EdgeInsets.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: HazeSpacing.lg),
          _content(context),
        ],
      ),
    );
  }

  Widget _content(BuildContext context) {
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
            const size = 56.0;
            const minimumGap = 8.0;
            final columns =
                ((bounds.maxWidth + minimumGap) / (size + minimumGap))
                    .floor()
                    .clamp(1, 5);
            final gap = columns == 1
                ? 0.0
                : (bounds.maxWidth - columns * size) / (columns - 1);
            return Wrap(
              spacing: gap,
              runSpacing: HazeSpacing.sm,
              children: [
                for (final avatar in AccountAvatar.values)
                  _AvatarChoice(
                    avatar: avatar,
                    selected: avatar == _draft,
                    onTap: _busy
                        ? null
                        : () => setState(() {
                            _draft = avatar;
                            _error = null;
                          }),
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
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: HazeButton(
                  key: const ValueKey('avatar-cancel'),
                  label: ScreenCopy.cancel,
                  semanticsIdentifier:
                      VaultSemanticIds.settingsProfileImageCancel,
                  kind: HazeButtonKind.secondary,
                  onPressed: _busy ? null : () => widget.onFinished(false),
                ),
              ),
              const SizedBox(width: HazeSpacing.sm),
              Expanded(
                child: HazeButton(
                  key: const ValueKey('avatar-save'),
                  label: _saving ? ScreenCopy.saving : ScreenCopy.save,
                  semanticsIdentifier:
                      VaultSemanticIds.settingsProfileImageSave,
                  onPressed: _busy || _draft == null ? null : _save,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AvatarChoice extends StatelessWidget {
  const _AvatarChoice({
    required this.avatar,
    required this.selected,
    this.onTap,
  });
  final AccountAvatar avatar;
  final bool selected;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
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
          customBorder: const CircleBorder(),
          child: SizedBox.square(
            dimension: 56,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                AccountAvatarImage(avatar: avatar, size: 56),
                if (selected)
                  Positioned(
                    right: -4,
                    bottom: -4,
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Theme.of(context).scaffoldBackgroundColor,
                          width: 2,
                        ),
                      ),
                      child: Icon(
                        Icons.check_rounded,
                        size: 16,
                        color: scheme.onPrimary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
