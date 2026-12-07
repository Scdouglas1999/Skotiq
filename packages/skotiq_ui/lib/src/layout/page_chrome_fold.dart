import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'shell_layout.dart';

/// Which edge a [PageChromeFold] folds toward.
enum PageChromeEdge { top, bottom }

/// On a phone held on its side the screen is about 360 dp tall, and a page's
/// header, tab rows, strips and pinned bars can take most of it. Under this
/// scope that chrome folds away while the content scrolls down and comes back
/// on any scroll up, or when the content is back at its top.
///
/// The shell mounts one per page. Chrome opts in by wrapping itself in a
/// [PageChromeFold]; everything else stays put. Nothing folds in portrait, on
/// a tablet or desktop, or while a screen reader is on.
class PageChromeScope extends StatefulWidget {
  const PageChromeScope({super.key, required this.page, required this.child});

  /// The page shown: a new page starts with its chrome unfolded.
  final String page;

  final Widget child;

  /// Content has to run this much further than the screen before scrolling
  /// it folds the chrome, so a page that only just overflows does not fold,
  /// fit, and unfold again.
  static const double minOverflow = 160;

  /// How far the content has to be scrolled down, both from its top and in
  /// one go, before the chrome folds.
  static const double foldAfter = 24;

  /// How far a scroll back up goes before the chrome returns.
  static const double unfoldAfter = 12;

  /// Whether chrome under [context] is folded away.
  static bool foldedOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_PageChromeFolded>()
          ?.notifier
          ?.value ??
      false;

  @override
  State<PageChromeScope> createState() => _PageChromeScopeState();
}

class _PageChromeScopeState extends State<PageChromeScope> {
  final ValueNotifier<bool> _folded = ValueNotifier<bool>(false);

  /// Scroll travel in the current direction: positive down, negative up.
  double _travel = 0;

  /// Whether the user is scrolling: between a drag's start and the end of
  /// the fling after it.
  bool _userScrolling = false;

  /// The scrollable the user last scrolled: the content the chrome folded
  /// for.
  BuildContext? _scrolled;

  bool get _enabled =>
      ShellLayout.of(context).phoneOnItsSide &&
      !MediaQuery.accessibleNavigationOf(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_enabled) _unfold();
  }

  @override
  void didUpdateWidget(PageChromeScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.page != oldWidget.page) _unfold();
  }

  void _unfold() {
    _travel = 0;
    _scrolled = null;
    _folded.value = false;
  }

  @override
  void dispose() {
    _folded.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification notification) {
    final metrics = notification.metrics;
    if (metrics.axis != Axis.vertical || !_enabled) return false;
    // Only the user's own scrolling (a drag and the fling after it) folds or
    // unfolds; a page that scrolls itself, such as the plan following its
    // running step, leaves the chrome as it is.
    if (notification is UserScrollNotification) {
      _userScrolling = notification.direction != ScrollDirection.idle;
      if (!_userScrolling) _travel = 0;
      return false;
    }
    final atTop = metrics.pixels <= metrics.minScrollExtent + 1;
    if (atTop) {
      _unfold();
      return false;
    }
    if (notification is! ScrollUpdateNotification || !_userScrolling) {
      return false;
    }
    _scrolled = notification.context;
    final delta = notification.scrollDelta;
    // A slow drag arrives as many small steps, so the travel in one
    // direction is summed and starts again when the direction turns.
    if (delta == null || delta == 0) return false;
    if ((delta > 0) != (_travel > 0)) _travel = 0;
    _travel += delta;
    final overflow = metrics.maxScrollExtent - metrics.minScrollExtent;
    if (_travel > PageChromeScope.foldAfter &&
        metrics.pixels > PageChromeScope.foldAfter &&
        overflow > PageChromeScope.minOverflow) {
      _folded.value = true;
    } else if (_travel < -PageChromeScope.unfoldAfter) {
      _folded.value = false;
    }
    return false;
  }

  /// Content that changed under folded chrome (a shorter panel, steps
  /// deleted) may no longer scroll, and then no scroll would ever bring the
  /// chrome back: it returns as soon as the content fits or sits at its top.
  ///
  /// Only the scrolled content counts: a page keeps other lists laid out
  /// (the tabs of an [IndexedStack]) that sit at their top while hidden.
  /// When the scrolled content is gone, the chrome returns.
  bool _onMetrics(ScrollMetricsNotification notification) {
    final metrics = notification.metrics;
    if (!_folded.value || metrics.axis != Axis.vertical) return false;
    final scrolled = _scrolled;
    if (scrolled == null || !scrolled.mounted) {
      _unfold();
      return false;
    }
    if (notification.context != scrolled) return false;
    final overflow = metrics.maxScrollExtent - metrics.minScrollExtent;
    if (overflow <= PageChromeScope.minOverflow ||
        metrics.pixels <= metrics.minScrollExtent + 1) {
      _unfold();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: _onMetrics,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: _PageChromeFolded(notifier: _folded, child: widget.child),
      ),
    );
  }
}

class _PageChromeFolded extends InheritedNotifier<ValueNotifier<bool>> {
  const _PageChromeFolded({required super.notifier, required super.child});
}

/// Chrome that folds away under a [PageChromeScope] while the page scrolls
/// down: a header folds up, a bar at the foot folds down.
class PageChromeFold extends StatelessWidget {
  const PageChromeFold({
    super.key,
    this.edge = PageChromeEdge.top,
    required this.child,
  });

  final PageChromeEdge edge;
  final Widget child;

  static const Duration _duration = Duration(milliseconds: 180);

  @override
  Widget build(BuildContext context) {
    final folded = PageChromeScope.foldedOf(context);
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: folded ? 0 : 1),
      duration: _duration,
      curve: Curves.easeOut,
      child: child,
      // One widget structure folded or not, so nothing in the chrome loses
      // its state when it folds.
      builder: (context, shown, child) {
        return ClipRect(
          child: Align(
            alignment: edge == PageChromeEdge.top
                ? Alignment.bottomCenter
                : Alignment.topCenter,
            heightFactor: shown,
            // Align loosens its child's width; the chrome keeps the full
            // width it would have had without the fold.
            child: _FullWidth(
              child: Visibility(
                visible: shown > 0,
                maintainState: true,
                maintainAnimation: true,
                maintainSize: true,
                child: child!,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Gives its child the full width its parent allows, when that is bounded.
class _FullWidth extends SingleChildRenderObjectWidget {
  const _FullWidth({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderFullWidth();
}

class _RenderFullWidth extends RenderProxyBox {
  static BoxConstraints _inner(BoxConstraints constraints) =>
      constraints.hasBoundedWidth
      ? constraints.copyWith(minWidth: constraints.maxWidth)
      : constraints;

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final inner = _inner(constraints);
    final child = this.child;
    return constraints.constrain(
      child == null ? inner.smallest : child.getDryLayout(inner),
    );
  }

  @override
  void performLayout() {
    final child = this.child;
    final inner = _inner(constraints);
    if (child == null) {
      size = inner.smallest;
      return;
    }
    child.layout(inner, parentUsesSize: true);
    size = constraints.constrain(child.size);
  }
}
