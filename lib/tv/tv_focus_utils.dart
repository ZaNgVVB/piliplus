import 'dart:async';
import 'dart:math' as math;

import 'package:PiliPlus/tv/tv_focus_region.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// 电视焦点相关的几何、可见性、方向选择与按键激活工具。
abstract final class TvFocusUtils {
  /// 面积超过屏幕该比例的焦点节点视为“页面级容器”（如全屏播放器），
  /// 不画焦点框、不模拟点按，也不作为自动聚焦目标。
  static const double _containerAreaRatio = 0.6;

  static bool isOkKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.select ||
      key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter ||
      key == LogicalKeyboardKey.gameButtonA ||
      key == LogicalKeyboardKey.gameButtonSelect;

  static bool isBackKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.goBack ||
      key == LogicalKeyboardKey.escape ||
      key == LogicalKeyboardKey.browserBack;

  /// 根视图的逻辑区域（已包含界面缩放）。
  static Rect get screenRect {
    final views = WidgetsBinding.instance.renderViews;
    if (views.isEmpty) {
      return Rect.zero;
    }
    return Offset.zero & views.first.size;
  }

  /// 节点的全局矩形；节点未布局或已脱离渲染树时返回 null。
  static Rect? rectOf(FocusNode node) {
    // 已卸载的节点（如滚出缓存区被回收的列表项）不能再取渲染对象
    final context = node.context;
    if (context == null || !context.mounted) {
      return null;
    }
    final renderObject = context.findRenderObject();
    if (renderObject == null || !renderObject.attached) {
      return null;
    }
    if (renderObject is RenderBox && !renderObject.hasSize) {
      return null;
    }
    try {
      return node.rect;
    } catch (_) {
      return null;
    }
  }

  static bool isContainerRect(Rect rect) {
    final screen = screenRect;
    final screenArea = screen.width * screen.height;
    return screenArea > 0 &&
        rect.width * rect.height > screenArea * _containerAreaRatio;
  }

  static Rect globalRectOf(RenderBox box) => MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );

  /// 要求在非滚动视口内至少露出可感知的有效区域（避免误选滚动边缘露出的 2px 卡片
  /// 或动画滑出中的 TabBarView/PageView 页面）。
  static bool _overlapsMeaningfully(Rect item, Rect bounds) {
    final inter = item.intersect(bounds);
    if (inter.width <= 1 || inter.height <= 1) {
      return false;
    }
    final minW = math.min(12.0, item.width * 0.35);
    final minH = math.min(12.0, item.height * 0.35);
    return inter.width >= minW && inter.height >= minH;
  }

  /// 计算节点所有祖先视口与屏幕交集的裁切矩形（用于裁剪焦点框，防止溢出覆盖顶栏/侧边栏）。
  static Rect? viewportClipRectOf(FocusNode node) {
    final ro = node.context?.findRenderObject();
    if (ro == null || !ro.attached) {
      return null;
    }
    var clip = screenRect;
    if (clip.isEmpty) {
      return null;
    }
    RenderObject? parent = ro.parent;
    while (parent != null) {
      if (parent is RenderOffstage && parent.offstage) {
        return null;
      }
      if (parent case final RenderAbstractViewport _ && final RenderBox box) {
        if (box.hasSize) {
          clip = clip.intersect(globalRectOf(box));
          if (clip.isEmpty) {
            return null;
          }
        }
      }
      parent = parent.parent;
    }
    return clip;
  }

  /// 查找 [node] 最近的非 PageView 可滚动视口（可选按滚动轴过滤）。
  static ({RenderAbstractViewport viewport, ScrollableState scrollable})?
  nearestScrollableViewportOf(FocusNode node, {Axis? axis}) {
    ({RenderAbstractViewport viewport, ScrollableState scrollable})? found;
    node.context?.visitAncestorElements((element) {
      if (element is RenderObjectElement) {
        final ro = element.renderObject;
        if (ro is RenderAbstractViewport) {
          final scrollable = element.findAncestorStateOfType<ScrollableState>();
          if (scrollable != null &&
              scrollable.position is! PageMetrics &&
              (axis == null ||
                  axisDirectionToAxis(scrollable.axisDirection) == axis)) {
            found = (viewport: ro, scrollable: scrollable);
            return false;
          }
        }
      }
      return true;
    });
    return found;
  }

  /// 焦点所在、沿移动方向滚动的普通列表视口（含 SingleChildScrollView）。
  /// PageView（含 TabBarView）除外：其他页即使已构建也不可见，不应被方向键选中。
  static Set<RenderAbstractViewport> scrollableViewportsOf(
    FocusNode focused,
    TraversalDirection direction,
  ) {
    final axis = switch (direction) {
      TraversalDirection.up || TraversalDirection.down => Axis.vertical,
      TraversalDirection.left || TraversalDirection.right => Axis.horizontal,
    };
    final result = <RenderAbstractViewport>{};
    focused.context?.visitAncestorElements((element) {
      if (element is RenderObjectElement) {
        final ro = element.renderObject;
        if (ro is RenderAbstractViewport) {
          final scrollable = element.findAncestorStateOfType<ScrollableState>();
          if (scrollable != null &&
              axisDirectionToAxis(scrollable.axisDirection) == axis &&
              scrollable.position is! PageMetrics) {
            result.add(ro);
          }
        }
      }
      return true;
    });
    return result;
  }

  /// 节点当前能否被遥控器到达：不在 Offstage 子树中，且处于屏幕和所有祖先视口之内。
  ///
  /// [scrollableViewports] 中的视口允许节点暂时滚出可视区：它们是当前焦点所在、
  /// 沿移动方向滚动的列表，移动过去后会自动滚动到可见位置。
  static bool isReachable(
    FocusNode node, {
    Set<RenderAbstractViewport> scrollableViewports = const {},
  }) {
    final rect = rectOf(node);
    if (rect == null || rect.isEmpty) {
      return false;
    }
    var allowOffscreen = false;
    RenderObject? parent = node.context!.findRenderObject()!.parent;
    while (parent != null) {
      if (parent is RenderOffstage && parent.offstage) {
        return false;
      }
      if (parent
          case final RenderAbstractViewport viewport && final RenderBox box) {
        if (box.hasSize) {
          if (scrollableViewports.contains(viewport)) {
            allowOffscreen = true;
          } else if (!_overlapsMeaningfully(rect, globalRectOf(box))) {
            return false;
          }
        }
      }
      parent = parent.parent;
    }
    return allowOffscreen || _overlapsMeaningfully(rect, screenRect);
  }

  static Axis axisOf(TraversalDirection direction) => switch (direction) {
    TraversalDirection.up || TraversalDirection.down => Axis.vertical,
    TraversalDirection.left || TraversalDirection.right => Axis.horizontal,
  };

  /// 次轴中心坐标：上下移动取 x，左右移动取 y。
  static double crossCenter(Rect rect, Axis axis) =>
      axis == Axis.vertical ? rect.center.dx : rect.center.dy;

  /// 纯几何方向选择（只用于没有列表结构的散布控件，可独立单测）：
  ///
  /// 1. 严格半平面前进过滤；
  /// 2. 优先匹配同通道（与当前控件次轴重叠或穿过 [anchorCoord]）的候选；
  /// 3. 通道内无候选时，回退到半平面内最近邻。
  static FocusNode? pickInDirection({
    required Rect originRect,
    required Iterable<FocusNode> candidates,
    required TraversalDirection direction,
    required double anchorCoord,
    Rect? Function(FocusNode node)? rectResolver,
  }) {
    final getRect = rectResolver ?? rectOf;
    final vertical = axisOf(direction) == Axis.vertical;

    FocusNode? bestAligned;
    var bestAlignedScore = double.infinity;

    FocusNode? bestFallback;
    var bestFallbackScore = double.infinity;

    for (final candidate in candidates) {
      final rect = getRect(candidate);
      if (rect == null || rect.isEmpty) {
        continue;
      }
      if (!_isInDirection(originRect, rect, direction)) {
        continue;
      }

      final mainGap = _mainAxisGap(originRect, rect, direction);
      final crossOverlap = vertical
          ? math.min(originRect.right, rect.right) -
                math.max(originRect.left, rect.left)
          : math.min(originRect.bottom, rect.bottom) -
                math.max(originRect.top, rect.top);
      final crossSpanStart = vertical ? rect.left : rect.top;
      final crossSpanEnd = vertical ? rect.right : rect.bottom;
      final crossCenter = vertical ? rect.center.dx : rect.center.dy;

      final anchorInSpan =
          anchorCoord >= crossSpanStart - 2.0 &&
          anchorCoord <= crossSpanEnd + 2.0;
      final double anchorDelta;
      if (anchorInSpan) {
        anchorDelta = (crossCenter - anchorCoord).abs() * 0.15;
      } else {
        final edgeDist = anchorCoord < crossSpanStart
            ? crossSpanStart - anchorCoord
            : anchorCoord - crossSpanEnd;
        anchorDelta = edgeDist + (crossCenter - anchorCoord).abs() * 0.4;
      }

      final isAligned = crossOverlap > 2.0 || anchorInSpan;
      if (isAligned) {
        final score = mainGap + anchorDelta * 3.0;
        if (score < bestAlignedScore) {
          bestAlignedScore = score;
          bestAligned = candidate;
        }
      } else {
        final crossGap = -crossOverlap;
        final score = mainGap * 1.5 + anchorDelta * 2.5 + crossGap * 2.0;
        if (score < bestFallbackScore) {
          bestFallbackScore = score;
          bestFallback = candidate;
        }
      }
    }

    return bestAligned ?? bestFallback;
  }

  static bool _isInDirection(
    Rect origin,
    Rect target,
    TraversalDirection direction,
  ) {
    final minH = math.min(origin.height, target.height);
    final minW = math.min(origin.width, target.width);
    return switch (direction) {
      TraversalDirection.down =>
        target.center.dy > origin.center.dy + 4.0 &&
            target.top >= origin.bottom - minH * 0.35,
      TraversalDirection.up =>
        target.center.dy < origin.center.dy - 4.0 &&
            target.bottom <= origin.top + minH * 0.35,
      TraversalDirection.right =>
        target.center.dx > origin.center.dx + 4.0 &&
            target.left >= origin.right - minW * 0.35,
      TraversalDirection.left =>
        target.center.dx < origin.center.dx - 4.0 &&
            target.right <= origin.left + minW * 0.35,
    };
  }

  static double _mainAxisGap(
    Rect origin,
    Rect target,
    TraversalDirection direction,
  ) {
    final edgeGap = switch (direction) {
      TraversalDirection.down => target.top - origin.bottom,
      TraversalDirection.up => origin.top - target.bottom,
      TraversalDirection.right => target.left - origin.right,
      TraversalDirection.left => origin.left - target.right,
    };
    if (edgeGap >= 0) {
      return edgeGap;
    }
    final centerDelta = switch (direction) {
      TraversalDirection.down => target.center.dy - origin.center.dy,
      TraversalDirection.up => origin.center.dy - target.center.dy,
      TraversalDirection.right => target.center.dx - origin.center.dx,
      TraversalDirection.left => origin.center.dx - target.center.dx,
    };
    return math.max(0.0, centerDelta * 0.5);
  }

  /// 沿 [direction] 进入一组节点（新列表项、新区域）时的落点：
  /// 优先落在进入边缘那一排/列，再取次轴最接近 [anchorCoord] 的节点。
  static FocusNode? pickEntryNode(
    Iterable<FocusNode> nodes,
    TraversalDirection direction,
    double anchorCoord,
  ) {
    final rects = <FocusNode, Rect>{
      for (final node in nodes)
        if (rectOf(node) case final rect? when !rect.isEmpty) node: rect,
    };
    if (rects.isEmpty) {
      return null;
    }
    double edgeOf(Rect r) => switch (direction) {
      TraversalDirection.down => r.top,
      TraversalDirection.up => r.bottom,
      TraversalDirection.right => r.left,
      TraversalDirection.left => r.right,
    };
    final edges = rects.values.map(edgeOf);
    final edgeRef = switch (direction) {
      TraversalDirection.down || TraversalDirection.right => edges.reduce(
        math.min,
      ),
      TraversalDirection.up || TraversalDirection.left => edges.reduce(
        math.max,
      ),
    };
    final axis = axisOf(direction);
    FocusNode? best;
    var bestScore = double.infinity;
    for (final MapEntry(key: node, value: rect) in rects.entries) {
      final edgeDist = (edgeOf(rect) - edgeRef).abs();
      final crossDist = (crossCenter(rect, axis) - anchorCoord).abs();
      final score = edgeDist * 2.5 + crossDist;
      if (score < bestScore) {
        bestScore = score;
        best = node;
      }
    }
    return best;
  }

  /// 从一组可达节点中选取逻辑上的左上首项（按 16dp 纵向行带归并后取最左）。
  static FocusNode? pickTopLeft(Iterable<FocusNode> nodes) {
    FocusNode? best;
    Rect? bestRect;
    for (final node in nodes) {
      final rect = rectOf(node);
      if (rect == null || rect.isEmpty) {
        continue;
      }
      final isBetter =
          best == null ||
          rect.top < bestRect!.top - 16 ||
          ((rect.top - bestRect.top).abs() <= 16 && rect.left < bestRect.left);
      if (isBetter) {
        best = node;
        bestRect = rect;
      }
    }
    return best;
  }

  /// 焦点域内没有选中项时（例如刚打开的页面/弹窗）：
  /// 1. 优先进入带 [TvFocusRegion.isPrimary] 标记的主内容区域（自动恢复记忆或落到首项）；
  /// 2. 否则优先在非导航栏/顶栏的正文控件中选取左上首项（设置页、弹窗均自然落到第一项）；
  /// 3. 最后兜底全部可见控件或页面级容器（如全屏播放器）。
  static bool focusFirst(FocusScopeNode scope) {
    final primaryRegion = TvFocusRegion.primaryInScope(scope);
    if (primaryRegion != null) {
      final target = primaryRegion.resolveEntryNode();
      if (target != null) {
        target.requestFocus();
        return true;
      }
    }

    final contentCandidates = <FocusNode>[];
    final chromeCandidates = <FocusNode>[];
    FocusNode? container;

    for (final node in scope.traversalDescendants) {
      if (node is FocusScopeNode || !node.canRequestFocus) {
        continue;
      }
      if (!isReachable(node)) {
        continue;
      }
      final rect = rectOf(node);
      if (rect == null || rect.isEmpty) {
        continue;
      }
      if (isContainerRect(rect)) {
        container ??= node;
        continue;
      }
      if (_isChromeNode(node)) {
        chromeCandidates.add(node);
      } else {
        contentCandidates.add(node);
      }
    }

    final best =
        pickTopLeft(contentCandidates) ??
        pickTopLeft(chromeCandidates) ??
        container;
    best?.requestFocus();
    return best != null;
  }

  /// 粗分顶栏/导航栏/返回按钮与正文控件，让未显式分区的一般页面也能默认落在正文首项。
  static bool _isChromeNode(FocusNode node) {
    final ctx = node.context;
    if (ctx == null) {
      return false;
    }
    var isChrome = false;
    var depth = 0;
    ctx.visitAncestorElements((element) {
      final w = element.widget;
      if (w is AppBar ||
          w is SliverAppBar ||
          w is NavigationBar ||
          w is BottomNavigationBar ||
          w is NavigationRail ||
          w is NavigationDrawer ||
          w is TabBar ||
          w is BackButton ||
          w is CloseButton) {
        isChrome = true;
        return false;
      }
      return ++depth < 24;
    });
    return isChrome;
  }

  static int _pointer = 0x3fff0000;

  /// 在 [position] 处模拟一次触摸按下/抬起；[hold] 不为零时模拟长按。
  static void pressAt(Offset position, {Duration hold = Duration.zero}) {
    final binding = GestureBinding.instance;
    final pointer = ++_pointer;
    binding.handlePointerEvent(
      PointerDownEvent(pointer: pointer, position: position),
    );
    void up() => binding.handlePointerEvent(
      PointerUpEvent(pointer: pointer, position: position),
    );
    if (hold == Duration.zero) {
      up();
    } else {
      Timer(hold, up);
    }
  }

  /// 对当前焦点控件执行“点击”：优先走控件自身的 [ActivateIntent] / [ButtonActivateIntent]，
  /// 若控件仅监听 onTapUp/onTapDown（如 PopupListTile）或没有激活动作，则在控件中心模拟点按。
  static void activatePrimaryFocus() {
    final node = FocusManager.instance.primaryFocus;
    final context = node?.context;
    if (node == null || context == null) {
      return;
    }
    if (node is FocusScopeNode) {
      focusFirst(node);
      return;
    }
    if (!_isNoOpInkResponse(context)) {
      const intent = ActivateIntent();
      final action = Actions.maybeFind<ActivateIntent>(context, intent: intent);
      if (action != null && action.isEnabled(intent)) {
        Actions.invoke(context, intent);
        return;
      }
      const buttonIntent = ButtonActivateIntent();
      final buttonAction = Actions.maybeFind<ButtonActivateIntent>(
        context,
        intent: buttonIntent,
      );
      if (buttonAction != null && buttonAction.isEnabled(buttonIntent)) {
        Actions.invoke(context, buttonIntent);
        return;
      }
    }
    final rect = rectOf(node);
    if (rect != null && !rect.isEmpty && !isContainerRect(rect)) {
      pressAt(rect.center);
    }
  }

  /// [InkResponse] 未设置 [InkResponse.onTap] 时仍会注册无操作 [ActivateIntent]，
  /// 如果它实际依赖 onTapUp/onTapDown（如 PopupListTile），需要跳过并改用模拟点按。
  static bool _isNoOpInkResponse(BuildContext context) {
    var noOp = false;
    var depth = 0;
    context.visitAncestorElements((element) {
      final widget = element.widget;
      if (widget is InkResponse) {
        noOp =
            widget.onTap == null &&
            (widget.onTapUp != null || widget.onTapDown != null);
        return false;
      }
      if (widget is Focus) {
        return false;
      }
      return ++depth < 6;
    });
    return noOp;
  }

  /// 判断焦点控件是否具备长按行为或附属弹出菜单。
  /// 无此类行为的按钮/Tab/设置项可在 OK 按下时立即触发，消除抬手延迟。
  static bool hasLongPressOrMenu(FocusNode? node) {
    final context = node?.context;
    if (node == null || context == null || node is FocusScopeNode) {
      return false;
    }
    final rect = rectOf(node);
    if (rect == null || rect.isEmpty || isContainerRect(rect)) {
      return false;
    }
    return _hasLongPressHandler(context) ||
        _findOverlappingMenu(context, rect) != null;
  }

  /// 菜单键 / 长按 OK：优先打开控件上的“更多”菜单（如视频卡片右下角的 ⋮），
  /// 没有时仅在控件确实支持长按时模拟长按；返回是否触发了长按行为。
  static bool longPressPrimaryFocus() {
    final node = FocusManager.instance.primaryFocus;
    final context = node?.context;
    if (node == null || context == null || node is FocusScopeNode) {
      return false;
    }
    final rect = rectOf(node);
    if (rect == null || rect.isEmpty || isContainerRect(rect)) {
      return false;
    }
    final menu = _findOverlappingMenu(context, rect);
    if (menu != null) {
      menu.showButtonMenu();
      return true;
    }
    if (!_hasLongPressHandler(context)) {
      return false;
    }
    pressAt(
      rect.center,
      hold: kLongPressTimeout + const Duration(milliseconds: 100),
    );
    return true;
  }

  static bool _hasLongPressHandler(BuildContext context) {
    var hasHandler = false;
    var depth = 0;
    context.visitAncestorElements((element) {
      final widget = element.widget;
      if (widget is InkResponse) {
        hasHandler = widget.onLongPress != null;
        return false;
      }
      if (widget is Focus) {
        return false;
      }
      return ++depth < 6;
    });
    if (hasHandler) {
      return true;
    }
    if (context is Element) {
      void visitChildren(Element element, int level) {
        if (hasHandler || level > 6) return;
        final widget = element.widget;
        if (widget is GestureDetector && widget.onLongPress != null) {
          hasHandler = true;
          return;
        }
        if (widget is Focus) return;
        element.visitChildren((child) => visitChildren(child, level + 1));
      }

      context.visitChildren((child) => visitChildren(child, 1));
    }
    return hasHandler;
  }

  /// 在焦点控件所在的 [Stack] 中查找落在控件范围内的 [PopupMenuButton]。
  static PopupMenuButtonState<dynamic>? _findOverlappingMenu(
    BuildContext context,
    Rect rect,
  ) {
    Element? stack;
    var depth = 0;
    context.visitAncestorElements((element) {
      if (element.widget is Stack) {
        stack = element;
        return false;
      }
      return ++depth < 48;
    });
    if (stack == null) {
      return null;
    }
    final area = rect.inflate(16);
    PopupMenuButtonState<dynamic>? menu;
    void visit(Element element) {
      if (menu != null) return;
      if (element is StatefulElement && element.state is PopupMenuButtonState) {
        final box = element.findRenderObject();
        if (box is RenderBox && box.attached && box.hasSize) {
          final center = box.localToGlobal(box.size.center(Offset.zero));
          if (area.contains(center)) {
            menu = element.state as PopupMenuButtonState<dynamic>;
            return;
          }
        }
      }
      element.visitChildren(visit);
    }

    stack!.visitChildren(visit);
    return menu;
  }
}
