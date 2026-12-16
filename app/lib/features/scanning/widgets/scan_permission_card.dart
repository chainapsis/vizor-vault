part of 'shared_scan_layout.dart';

/// Keeps the existing action identifier when the permission card replaces a page.
class ScanPermissionAction extends StatelessWidget {
  const ScanPermissionAction({
    super.key,
    required this.label,
    required this.identifier,
    required this.onPressed,
  });

  final String label;
  final String identifier;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => foundation.VaultButton(
    identifier: identifier,
    label: label,
    onPressed: onPressed,
  );
}

class _PermissionCard extends StatelessWidget {
  const _PermissionCard({
    required this.title,
    required this.message,
    required this.close,
    required this.maxHeight,
    this.actions,
    this.support,
    this.footer,
  });

  final double maxHeight;
  final String title, message;
  final Widget close;
  final Widget? actions, support, footer;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surface,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
                builder: (context, bounds) {
                  final style = DefaultTextStyle.of(context).style.merge(
                    context.type.headline.copyWith(color: colors.onSurface),
                  );
                  final heading = Semantics(
                    header: true,
                    child: Text(
                      title,
                      textAlign: TextAlign.center,
                      style: style,
                    ),
                  );
                  final fit = balancedTitleLayout(
                    title: title,
                    style: style,
                    scaler: MediaQuery.textScalerOf(context),
                    direction: Directionality.of(context),
                    maxWidth: bounds.maxWidth - 88,
                    locale: Localizations.maybeLocaleOf(context),
                    bold: MediaQuery.boldTextOf(context),
                  );
                  if (fit.style.fontSize != style.fontSize) {
                    return Column(
                      children: [
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: close,
                        ),
                        heading,
                      ],
                    );
                  }
                  return Row(
                    children: [
                      const SizedBox(width: 44),
                      Expanded(child: heading),
                      close,
                    ],
                  );
                },
              ),
              Flexible(
                child: ScrollAffordance(
                  expand: false,
                  fadeColor: colors.surface,
                  builder: (scroll) => SingleChildScrollView(
                    controller: scroll,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 276),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const ResultBadge(tone: ResultTone.warn),
                            const SizedBox(height: 24),
                            Text(
                              ScreenCopy.cameraAccessNeeded,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 24,
                                height: 32 / 24,
                                fontWeight: FontWeight.w600,
                                color: colors.onSurface,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Semantics(
                              liveRegion: true,
                              child: Text(
                                message,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 16,
                                  height: 24 / 16,
                                  color: context.secondaryText,
                                ),
                              ),
                            ),
                            if (actions != null || support != null) ...[
                              const SizedBox(height: 16),
                              VaultSupportActions(
                                details: support,
                                actions: [?actions],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 50),
                child: footer,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
