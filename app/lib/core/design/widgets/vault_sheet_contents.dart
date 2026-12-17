part of 'vault_sheet.dart';

/// The close action stays fixed while content scrolls above the keyboard.
class VaultSheetContents extends StatefulWidget {
  const VaultSheetContents({
    super.key,
    required this.title,
    required this.child,
    required this.onClose,
    this.closeLabel = ScreenCopy.close,
    this.closeIdentifier = VaultSemanticIds.actionClose,
    this.closeKey,
    this.constrainBody = false,
    this.showTitle = true,
  }) : assert(title != ''),
       assert(showTitle || constrainBody);

  final String title;
  final Widget child;
  final VoidCallback? onClose;
  final String closeLabel;
  final String closeIdentifier;
  final Key? closeKey;

  /// Keep an existing caller-owned scroll view and footer below the header.
  final bool constrainBody;

  /// Hero-led sheets retain their route name without a visible title row.
  final bool showTitle;

  @override
  State<VaultSheetContents> createState() => _VaultSheetContentsState();
}

class _VaultSheetContentsState extends State<VaultSheetContents> {
  final _bodyKey = GlobalKey(debugLabel: 'vault-sheet-body');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final contents = KeyedSubtree(key: _bodyKey, child: widget.child);
    final header = Padding(
      padding: const EdgeInsetsDirectional.only(
        start: VaultSheetTokens.side,
        top: VaultSheetTokens.top,
        end: VaultSheetTokens.side + VaultSheetTokens.titleClearance,
      ),
      child: Semantics(
        header: true,
        child: Text(
          widget.title,
          textAlign: TextAlign.start,
          style: VaultSheetTokens.title,
        ),
      ),
    );
    final body = DefaultTextStyle.merge(
      style: const TextStyle(fontSize: 16, height: 22 / 16),
      child: contents,
    );
    Widget scrolling({required bool includeHeader}) => ScrollAffordance(
      expand: false,
      topFadeHeight: 20,
      bottomFadeHeight: 28,
      fadeColor: theme.scaffoldBackgroundColor,
      builder: (scroll) => SingleChildScrollView(
        controller: scroll,
        padding: includeHeader
            ? const EdgeInsets.only(bottom: VaultSheetTokens.bottom)
            : const EdgeInsets.fromLTRB(
                VaultSheetTokens.side,
                VaultSheetTokens.titleGap,
                VaultSheetTokens.side,
                VaultSheetTokens.bottom,
              ),
        child: includeHeader
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  header,
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      VaultSheetTokens.side,
                      VaultSheetTokens.titleGap,
                      VaultSheetTokens.side,
                      0,
                    ),
                    child: body,
                  ),
                ],
              )
            : body,
      ),
    );
    return Semantics(
      container: !widget.showTitle,
      namesRoute: !widget.showTitle,
      label: widget.showTitle ? null : widget.title,
      child: Theme(
        data: theme.copyWith(
          textTheme: theme.textTheme.copyWith(
            bodyMedium: theme.textTheme.bodyMedium?.copyWith(
              fontSize: 16,
              height: 22 / 16,
            ),
          ),
        ),
        child: LayoutBuilder(
          builder: (context, bounds) {
            final titlePainter =
                TextPainter(
                  text: TextSpan(
                    text: widget.title,
                    style: DefaultTextStyle.of(context).style
                        .merge(VaultSheetTokens.title),
                  ),
                  textDirection: Directionality.of(context),
                  textScaler: MediaQuery.textScalerOf(context),
                )..layout(
                  maxWidth: math.max(
                    0,
                    bounds.maxWidth -
                        VaultSheetTokens.side * 2 -
                        VaultSheetTokens.titleClearance,
                  ),
                );
            final headerHeight = VaultSheetTokens.top + titlePainter.height;
            titlePainter.dispose();
            // A keyboard can leave less room than the full-scaled title itself.
            // Share the scroll in that viewport so every word remains reachable.
            final scrollHeader =
                !widget.constrainBody &&
                bounds.maxHeight <
                    headerHeight +
                        VaultSheetTokens.titleGap +
                        VaultSheetTokens.closeSize;
            return Stack(
              children: [
                if (!widget.showTitle)
                  contents
                else if (scrollHeader)
                  scrolling(includeHeader: true)
                else
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      header,
                      Flexible(
                        child: widget.constrainBody
                            ? Padding(
                                padding: const EdgeInsets.only(
                                  top: VaultSheetTokens.titleGap,
                                ),
                                child: contents,
                              )
                            : scrolling(includeHeader: false),
                      ),
                    ],
                  ),
                PositionedDirectional(
                  top: VaultSheetTokens.closeTop,
                  end: VaultSheetTokens.closeEnd,
                  child: VaultIdentifiedSemantics(
                    identifier: widget.closeIdentifier,
                    child: IconButton(
                      key: widget.closeKey,
                      onPressed: widget.onClose,
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.transparent,
                        shape: const StadiumBorder(),
                        minimumSize: const Size.square(
                          VaultSheetTokens.closeSize,
                        ),
                        maximumSize: const Size.square(
                          VaultSheetTokens.closeSize,
                        ),
                        padding: EdgeInsets.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: VaultCircularButton(
                        visualKey: const ValueKey('vault-sheet-close-circle'),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surface,
                          shape: BoxShape.circle,
                        ),
                        child: VaultIcon(
                          VaultGlyph.close,
                          size: VaultSheetTokens.closeGlyph,
                          semanticLabel: widget.closeLabel,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
