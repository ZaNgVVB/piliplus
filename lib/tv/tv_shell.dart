import 'dart:async';
import 'dart:math' as math;

import 'package:PiliPlus/tv/tv_focus_region.dart';
import 'package:PiliPlus/tv/tv_focus_utils.dart';
import 'package:PiliPlus/tv/tv_traversal_policy.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

export 'package:PiliPlus/tv/tv_traversal_policy.dart' show TvTraversalPolicy;

/// 路由事件观察者：路由推入、弹出或替换时立即通知 [TvShell] 刷新焦点，
/// 替代盲目等待转场定时器的做法。
class TvFocusNavigatorObserver extends NavigatorObserver {
  TvFocusNavigatorObserver();

  static final ValueNotifier<int> routeRevision = ValueNotifier<int>(0);

  void _notify() {
    routeRevision.value++;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _notify();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _notify();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _notify();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _notify();
  }
}

/// 电视模式的全局外壳，包在 Navigator 外层：
/// - [TvTraversalPolicy]：分区焦点图 + 轴向锁列 + 视口预滚与舒适区对齐；
/// - 遥控器 OK / 菜单 / 返回键处理（无长按菜单的控件按下即触发，消除抬手延迟）；
/// - 零 `setState`、支持视口裁切的焦点框绘制，并在路由切换后事件驱动落焦。
class TvShell extends StatelessWidget {
  const TvShell({super.key, required this.child, this.onBack});

  final Widget child;

  /// 未被当前焦点控件（如播放器控制栏、弹窗）消费的返回/ESC 键兜底回调。
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    return FocusTraversalGroup(
      policy: TvTraversalPolicy(),
      child: _TvRemoteHandler(
        onBack: onBack,
        child: _TvFocusHighlight(child: child),
      ),
    );
  }
}

/// 遥控器按键处理：
/// - 无长按行为/无重叠菜单的普通控件（Tab、导航项、按钮、设置项）：OK 在按下瞬间即触发，
///   消除抬手才响应的迟滞感，并屏蔽按住时的重复事件；
/// - 支持长按或带“更多”菜单的控件（如视频卡片）：按住超过 [_longPressDuration] 触发菜单/长按，
///   短按松开触发点击；菜单键随时直接打开；
/// - 未被内部消费的 ESC / 浏览器返回键交由 [onBack] 统一回退。
class _TvRemoteHandler extends StatefulWidget {
  const _TvRemoteHandler({required this.child, this.onBack});

  final Widget child;
  final VoidCallback? onBack;

  @override
  State<_TvRemoteHandler> createState() => _TvRemoteHandlerState();
}

class _TvRemoteHandlerState extends State<_TvRemoteHandler> {
  static const _longPressDuration = Duration(milliseconds: 500);

  LogicalKeyboardKey? _pressedKey;
  FocusNode? _pressedNode;
  bool _activatedOnDown = false;
  bool _longPressed = false;
  Timer? _longPressTimer;

  static TraversalDirection? _arrowDirection(LogicalKeyboardKey key) =>
      switch (key) {
        LogicalKeyboardKey.arrowUp => TraversalDirection.up,
        LogicalKeyboardKey.arrowDown => TraversalDirection.down,
        LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
        LogicalKeyboardKey.arrowRight => TraversalDirection.right,
        _ => null,
      };

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_onEarlyKeyEvent);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_onEarlyKeyEvent);
    _longPressTimer?.cancel();
    super.dispose();
  }

  /// 遥控器没有 Tab 键，有些控件会把方向键整个吃掉，焦点就出不来了：
  /// - [RadioGroup] 把方向键用作“切换选中项”并在首尾循环；
  /// - 横向 [Slider] / [RangeSlider] 在默认导航模式下用上下键调节数值。
  /// 电视上这些按键改为普通的方向导航，选择交给 OK 键、调节保留左右键。
  KeyEventResult _onEarlyKeyEvent(KeyEvent event) {
    final direction = _arrowDirection(event.logicalKey);
    final node = FocusManager.instance.primaryFocus;
    final context = node?.context;
    if (direction == null || context == null) {
      return KeyEventResult.ignored;
    }
    final vertical =
        direction == TraversalDirection.up ||
        direction == TraversalDirection.down;
    if (!_trapsArrowKey(context, vertical: vertical)) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyUpEvent) {
      node!.focusInDirection(direction);
    }
    return KeyEventResult.handled;
  }

  static bool _trapsArrowKey(BuildContext context, {required bool vertical}) {
    var traps = false;
    context.visitAncestorElements((element) {
      final widget = element.widget;
      traps =
          widget is RadioGroup ||
          (vertical && (widget is Slider || widget is RangeSlider));
      return !traps;
    });
    return traps;
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.contextMenu) {
      if (event is KeyDownEvent) {
        TvFocusUtils.longPressPrimaryFocus();
      }
      return KeyEventResult.handled;
    }

    if ((key == LogicalKeyboardKey.escape ||
            key == LogicalKeyboardKey.browserBack) &&
        widget.onBack != null) {
      if (event is KeyDownEvent) {
        widget.onBack!();
      }
      return KeyEventResult.handled;
    }

    if (!TvFocusUtils.isOkKey(key)) {
      return KeyEventResult.ignored;
    }

    if (event is KeyDownEvent) {
      final primary = FocusManager.instance.primaryFocus;
      _pressedKey = key;
      _pressedNode = primary;
      _longPressed = false;
      _longPressTimer?.cancel();

      if (TvFocusUtils.hasLongPressOrMenu(primary)) {
        _activatedOnDown = false;
        _longPressTimer = Timer(_longPressDuration, () {
          if (identical(FocusManager.instance.primaryFocus, _pressedNode) &&
              TvFocusUtils.longPressPrimaryFocus()) {
            _longPressed = true;
          }
        });
      } else {
        _activatedOnDown = true;
        TvFocusUtils.activatePrimaryFocus();
      }
      return KeyEventResult.handled;
    }

    if (_pressedKey != key) {
      return KeyEventResult.ignored;
    }

    if (event is KeyUpEvent) {
      final shouldActivate = !_activatedOnDown && !_longPressed;
      _pressedKey = null;
      _pressedNode = null;
      _activatedOnDown = false;
      _longPressed = false;
      _longPressTimer?.cancel();
      if (shouldActivate) {
        TvFocusUtils.activatePrimaryFocus();
      }
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      onKeyEvent: _onKeyEvent,
      child: widget.child,
    );
  }
}

class _HighlightModel extends ChangeNotifier {
  Rect? from;
  Rect? to;
  Rect? clipRect;
  bool fadeOnly = false;
  Color color = Colors.white;

  bool updateColor(Color next) {
    if (color == next) {
      return false;
    }
    color = next;
    notifyListeners();
    return true;
  }

  void notify() => notifyListeners();
}

/// 全局焦点框：跟随当前焦点控件绘制描边，通过 [ChangeNotifier] 直接驱动
/// [CustomPainter] 重绘（零 `setState`），并按祖先视口自动裁切，避免溢出覆盖顶栏/侧边栏。
class _TvFocusHighlight extends StatefulWidget {
  const _TvFocusHighlight({required this.child});

  final Widget child;

  @override
  State<_TvFocusHighlight> createState() => _TvFocusHighlightState();
}

class _TvFocusHighlightState extends State<_TvFocusHighlight>
    with TickerProviderStateMixin {
  final GlobalKey _paintKey = GlobalKey();
  final _HighlightModel _model = _HighlightModel();
  late final Ticker _ticker = createTicker(_onTick);
  late final AnimationController _moveController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 110),
  );
  late final Listenable _repaintListenable = Listenable.merge(<Listenable>[
    _model,
    _moveController,
  ]);

  FocusNode? _node;
  TvFocusRegionState? _region;

  /// 移动动画的起点：旧焦点节点、它在切换瞬间的位置，以及当时焦点框的位置
  FocusNode? _fromNode;
  Rect? _fromNodeStart;
  Rect? _fromRingStart;

  Duration _trackRemaining = Duration.zero;
  Duration _lastTickElapsed = Duration.zero;
  Timer? _autoFocusRetryTimer;
  Timer? _watchdogTimer;
  Timer? _recoverTimer;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_onFocusChanged);
    TvFocusNavigatorObserver.routeRevision.addListener(_onRouteChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onFocusChanged());
    // 轻量兜底：仅在动画空闲且焦点节点因 Obx/Offstage 静默消失时才介入，零 setState
    _watchdogTimer = Timer.periodic(const Duration(milliseconds: 600), (_) {
      if (mounted && !_ticker.isActive) {
        _update();
      }
    });
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onFocusChanged);
    TvFocusNavigatorObserver.routeRevision.removeListener(_onRouteChanged);
    _autoFocusRetryTimer?.cancel();
    _watchdogTimer?.cancel();
    _recoverTimer?.cancel();
    _ticker.dispose();
    _moveController.dispose();
    _model.dispose();
    super.dispose();
  }

  void _onRouteChanged() {
    if (!mounted) return;
    _track(const Duration(milliseconds: 350));
    _scheduleAutoFocusIfNeeded();
  }

  void _onFocusChanged() {
    if (!mounted) return;
    final primary = FocusManager.instance.primaryFocus;
    TvFocusRegion.recordFocus(primary);
    _track(const Duration(milliseconds: 400));
    _update();
    if (primary is FocusScopeNode) {
      _scheduleAutoFocusIfNeeded(scope: primary);
    } else {
      _autoFocusRetryTimer?.cancel();
    }
  }

  /// 路由切入或焦点停留在作用域上时，首帧立即尝试落焦；若新页面尚未构建完成，
  /// 再补一次短延迟重试，避免原先固定等待 350ms 的空窗。
  void _scheduleAutoFocusIfNeeded({FocusScopeNode? scope}) {
    _autoFocusRetryTimer?.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final current = FocusManager.instance.primaryFocus;
      if (current is! FocusScopeNode) {
        return;
      }
      if (scope != null && !identical(current, scope)) {
        return;
      }
      if (TvFocusUtils.focusFirst(current)) {
        return;
      }
      _autoFocusRetryTimer = Timer(const Duration(milliseconds: 150), () {
        if (!mounted) return;
        final retryCurrent = FocusManager.instance.primaryFocus;
        if (retryCurrent is FocusScopeNode) {
          TvFocusUtils.focusFirst(retryCurrent);
        }
      });
    });
  }

  void _track(Duration duration) {
    if (duration > _trackRemaining) {
      _trackRemaining = duration;
    }
    if (!_ticker.isActive) {
      _lastTickElapsed = Duration.zero;
      _ticker.start();
    }
  }

  void _onTick(Duration elapsed) {
    final dt = elapsed - _lastTickElapsed;
    _lastTickElapsed = elapsed;
    if (dt > Duration.zero) {
      _trackRemaining -= dt;
    }
    _update();
    if (_trackRemaining <= Duration.zero) {
      _trackRemaining = Duration.zero;
      _ticker.stop();
    }
  }

  Rect? get _interpolatedRect {
    final from = _model.from;
    final to = _model.to;
    if (to == null) return null;
    if (from == null || _model.fadeOnly) return to;
    return Rect.lerp(
      from,
      to,
      Curves.easeOutCubic.transform(_moveController.value),
    );
  }

  void _recoverIfUnreachable(FocusNode? node) {
    if (node == null ||
        node is FocusScopeNode ||
        TvFocusUtils.isReachable(node)) {
      _recoverTimer?.cancel();
      _recoverTimer = null;
      return;
    }
    _recoverTimer ??= Timer(const Duration(milliseconds: 250), () {
      _recoverTimer = null;
      if (!mounted) return;
      final current = FocusManager.instance.primaryFocus;
      if (current != null &&
          current is! FocusScopeNode &&
          !TvFocusUtils.isReachable(current)) {
        if (current.nearestScope case final scope?) {
          TvFocusUtils.focusFirst(scope);
        }
      }
    });
  }

  void _update() {
    final node = FocusManager.instance.primaryFocus;
    _recoverIfUnreachable(node);

    final (rect, clipRect) = _geometryFor(node);
    if (!identical(node, _node)) {
      final prevNode = _node;
      final prevRegion = _region;
      final nextRegion = TvFocusRegion.of(node);
      final prevRect = _interpolatedRect;

      _fromNode = null;
      _node = node;
      _region = nextRegion;
      _model.clipRect = clipRect;

      if (prevRect != null && rect != null) {
        final screen = TvFocusUtils.screenRect;
        final maxGlideDist =
            math.sqrt(
              screen.width * screen.width + screen.height * screen.height,
            ) *
            0.42;
        final dist = (prevRect.center - rect.center).distance;
        final crossedRegion =
            (prevRegion != null || nextRegion != null) &&
            !identical(prevRegion, nextRegion);

        if (crossedRegion || dist > maxGlideDist) {
          // 跨大区或远距离跳转时改为就地淡入，消除半屏飞框带来的非线性错觉
          _model
            ..fadeOnly = true
            ..from = rect
            ..to = rect;
        } else {
          _fromNode = prevNode;
          _fromNodeStart = _geometryFor(prevNode).$1;
          _fromRingStart = prevRect;
          _model
            ..fadeOnly = false
            ..from = prevRect
            ..to = rect;
        }
        _moveController.forward(from: 0);
      } else {
        _model
          ..fadeOnly = false
          ..from = rect
          ..to = rect;
        _moveController.value = 1;
      }
      _model.notify();
    } else {
      final from = _moveController.isAnimating
          ? _followedFromRect() ?? _model.from
          : rect;
      if (rect != _model.to ||
          clipRect != _model.clipRect ||
          from != _model.from) {
        _model
          ..from = from
          ..to = rect
          ..clipRect = clipRect
          ..notify();
      }
    }
  }

  /// 移动动画期间让起点随旧节点一起滚动：内容滚动时焦点框与内容同步，
  /// 固定焦点线滚动下焦点框基本停在原位，不会先下沉再回弹。
  Rect? _followedFromRect() {
    final node = _fromNode;
    final nodeStart = _fromNodeStart;
    final ringStart = _fromRingStart;
    if (node == null ||
        nodeStart == null ||
        ringStart == null ||
        node.context?.mounted != true) {
      return null;
    }
    final live = _geometryFor(node).$1;
    return live == null
        ? null
        : ringStart.shift(live.topLeft - nodeStart.topLeft);
  }

  (Rect?, Rect?) _geometryFor(FocusNode? node) {
    if (node == null || node is FocusScopeNode) {
      return (null, null);
    }
    final box = _paintKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) {
      return (null, null);
    }
    final global = TvFocusUtils.rectOf(node);
    if (global == null ||
        global.isEmpty ||
        TvFocusUtils.isContainerRect(global) ||
        !TvFocusUtils.isReachable(node)) {
      return (null, null);
    }
    final localRect = box.globalToLocal(global.topLeft) & global.size;
    final globalClip = TvFocusUtils.viewportClipRectOf(node);
    final localClip = globalClip == null
        ? null
        : box.globalToLocal(globalClip.topLeft) & globalClip.size;
    return (localRect, localClip);
  }

  bool _onScroll(ScrollNotification notification) {
    _track(const Duration(milliseconds: 220));
    return false;
  }

  @override
  Widget build(BuildContext context) {
    _model.updateColor(ColorScheme.of(context).primary);
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              key: _paintKey,
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _FocusRingPainter(
                    model: _model,
                    animation: _moveController,
                    repaint: _repaintListenable,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FocusRingPainter extends CustomPainter {
  _FocusRingPainter({
    required this.model,
    required this.animation,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final _HighlightModel model;
  final Animation<double> animation;

  @override
  void paint(Canvas canvas, Size size) {
    final to = model.to;
    if (to == null) return;

    final t = Curves.easeOutCubic.transform(animation.value);
    final Rect rect;
    final double opacity;
    if (model.fadeOnly || model.from == null) {
      rect = to;
      opacity = model.fadeOnly ? t.clamp(0.0, 1.0) : 1.0;
    } else {
      rect = Rect.lerp(model.from, to, t) ?? to;
      opacity = 1.0;
    }
    if (opacity <= 0.01) return;

    final clipRect = model.clipRect;
    if (clipRect != null) {
      canvas
        ..save()
        ..clipRect(clipRect.inflate(4));
    }

    final color = model.color;
    final rrect = RRect.fromRectAndRadius(
      rect.inflate(3),
      const Radius.circular(12),
    );
    canvas
      ..drawRRect(
        rrect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 7
          ..color = color.withValues(alpha: 0.35 * opacity),
      )
      ..drawRRect(
        rrect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..color = color.withValues(alpha: opacity),
      )
      ..drawRRect(
        rrect.deflate(2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = Colors.white.withValues(alpha: 0.9 * opacity),
      );

    if (clipRect != null) {
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_FocusRingPainter oldDelegate) =>
      oldDelegate.model != model || oldDelegate.animation != animation;
}
