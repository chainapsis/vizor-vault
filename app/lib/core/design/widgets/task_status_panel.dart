part of 'task_components.dart';

/// One status hierarchy for recoverable failures and blocked actions.
class VaultStatusPanel extends StatelessWidget {
  const VaultStatusPanel({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    required this.primary,
    this.secondary,
    this.supportDetails,
    this.centerContent = false,
    this.supplement,
    this.badge,
  });

  final VaultGlyph icon;
  final String title;
  final String? message;
  final Widget primary;
  final Widget? secondary;
  final Widget? supportDetails;
  final bool centerContent;
  final Widget? supplement;
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final content = <Widget>[
      Align(
        alignment: Alignment.center,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 310),
          child: VaultStatusBlock(
            icon: icon,
            title: title,
            body: message,
            liveRegion: true,
            badge: badge,
          ),
        ),
      ),
      const SizedBox(height: VaultSpacing.lg),
      if (supplement != null) ...[
        supplement!,
        const SizedBox(height: VaultSpacing.lg),
      ],
      VaultSupportActions(
        details: supportDetails,
        actions: [
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              primary,
              if (secondary case final secondary?) ...[
                const SizedBox(height: VaultSpacing.xs),
                secondary,
              ],
            ],
          ),
        ],
      ),
    ];
    if (centerContent) {
      return VaultShortStatusLayout(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: VaultSpacing.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: content,
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, bounds) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: bounds.maxHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: VaultSpacing.md),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MediaQuery.sizeOf(context).height < 640
                  ? MainAxisAlignment.center
                  : MainAxisAlignment.start,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: content,
            ),
          ),
        ),
      ),
    );
  }
}

/// Centers short public task content inside its usable body; long content scrolls.
class VaultShortStatusLayout extends StatelessWidget {
  const VaultShortStatusLayout({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) => ScrollAffordance(
      builder: (scroll) => SingleChildScrollView(
        controller: scroll,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: bounds.maxHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [child],
          ),
        ),
      ),
    ),
  );
}
