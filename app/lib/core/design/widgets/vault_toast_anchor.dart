part of 'vault_toast.dart';

enum VaultToastEdge { header, dock, topRight }

/// Measures navigation and action bounds without changing their layout.
class VaultToastAnchor extends StatefulWidget {
  const VaultToastAnchor({
    super.key,
    required this.child,
    this.edge = VaultToastEdge.header,
  });

  final Widget child;
  final VaultToastEdge edge;

  @override
  State<VaultToastAnchor> createState() => _VaultToastAnchorState();
}

class _VaultToastAnchorState extends State<VaultToastAnchor> {
  final _key = GlobalKey();
  _VaultToastHostState? _host;
  Route<dynamic>? _route;
  bool _current = true;
  bool _scheduled = false;
  ScrollPosition? _position;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final host = _ToastScope.maybeOf(context);
    if (!identical(host, _host)) _host?.removeAnchor(this);
    _host = host;
    _route = ModalRoute.of(context);
    // Cached Home/Settings sections share one route but only the active section
    // paints. Its header and Dock alone constrain the transient surface.
    _current =
        (ModalRoute.isCurrentOf(context) ?? true) &&
        TickerMode.valuesOf(context).enabled;
    final position = _current ? Scrollable.maybeOf(context)?.position : null;
    if (position != _position) {
      _position?.removeListener(_onScroll);
      _position = position;
      position?.addListener(_onScroll);
    }
    _measure();
  }

  void _onScroll() {
    if (_host?._visible != null && _route == _host?._route) _measure();
  }

  void _measure() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      final box = _key.currentContext?.findRenderObject();
      if (_current && box is RenderBox && box.attached && box.hasSize) {
        _host?.setAnchor(this, _route, widget.edge, box);
      } else {
        _host?.removeAnchor(this);
      }
    });
  }

  @override
  void dispose() {
    _position?.removeListener(_onScroll);
    _host?.removeAnchor(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _MeasureToastAnchor(key: _key, onLayout: _measure, child: widget.child);
}

class _MeasureToastAnchor extends SingleChildRenderObjectWidget {
  const _MeasureToastAnchor({
    super.key,
    required this.onLayout,
    required super.child,
  });
  final VoidCallback onLayout;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _ToastAnchorBox(onLayout);

  @override
  void updateRenderObject(BuildContext context, _ToastAnchorBox renderObject) {
    renderObject.onLayout = onLayout;
  }
}

class _ToastAnchorBox extends RenderProxyBox {
  _ToastAnchorBox(this.onLayout);
  VoidCallback onLayout;
  @override
  void performLayout() {
    super.performLayout();
    onLayout();
  }
}
