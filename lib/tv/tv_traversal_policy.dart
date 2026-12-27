import 'dart:math' as math;

import 'package:PiliPlus/tv/tv_focus_region.dart';
import 'package:PiliPlus/tv/tv_focus_scroll.dart';
import 'package:PiliPlus/tv/tv_focus_utils.dart';
import 'package:PiliPlus/tv/tv_sliver_navigator.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

class _TraversalSession {
  Axis? anchorAxis;
  double? anchorCoord;
  WeakReference<FocusNode>? lastNode;

  /// 每次按键递增，延迟执行的移动据此判断期间是否有新操作
  int generation = 0;

  /// 正在等待滚动构建目标的移动，以及期间累积的同向按键
  TraversalDirection? pendingDirection;
  WeakReference<FocusNode>? pendingFrom;
  DateTime? pendingSince;
  int queuedMoves = 0;

  void resetAnchor() {
    anchorAxis = null;
    anchorCoord = null;
    lastNode = null;
  }

  void clearPending() {
    pendingDirection = null;
    pendingFrom = null;
    pendingSince = null;
    queuedMoves = 0;
  }
}

/// 电视端方向导航策略，替换 Flutter 默认的几何投射算法，按以下顺序查找：
///
/// 1. **列表/网格结构**：焦点在列表/网格内时按索引移动（[TvSliverNavigator]），
///    网格严格按行列走，不受卡片尺寸和滚动中瞬时坐标影响；
/// 2. **同一可滚视口**：跨 sliver（列表头部按钮 ↔ 网格）时在视口内按方向选取；
///    视口内暂无目标但沿方向仍有内容时，先滚出一段再重试；
/// 3. **区域**：同 [TvFocusRegion] 内 → 区域邻接跳转 / 边界锁；
/// 4. **全局几何兜底**：弹窗、设置页等没有列表结构的页面。
///
/// 连续沿同一轴移动时保留锚点坐标，跨过宽横幅、不足一行的尾行后仍回到原列。
/// 落焦后由 [TvFocusScroll] 做固定焦点线滚动。目标需要先滚动构建时，
/// 期间同方向的按键会排队（最多 [_maxQueuedMoves] 次）并在落焦后继续执行。
class TvTraversalPolicy extends FocusTraversalPolicy {
  TvTraversalPolicy({super.requestFocusCallback});

  static const int _maxQueuedMoves = 2;
  static const Duration _pendingTimeout = Duration(milliseconds: 800);

  /// 沿方向剩余的可滚动距离小于该值时不再“先滚一段”，避免底部留白引起抖动
  static const double _minRemainingToReveal = 28.0;

  static final ReadingOrderTraversalPolicy _readingOrder =
      ReadingOrderTraversalPolicy();

  final Expando<_TraversalSession> _sessions = Expando<_TraversalSession>(
    'TvTraversalSession',
  );

  @override
  Iterable<FocusNode> sortDescendants(
    Iterable<FocusNode> descendants,
    FocusNode currentNode,
  ) => _readingOrder.sortDescendants(descendants, currentNode);

  _TraversalSession _sessionFor(FocusScopeNode scope) =>
      _sessions[scope] ??= _TraversalSession();

  @override
  FocusNode? findFirstFocusInDirection(
    FocusNode currentNode,
    TraversalDirection direction,
  ) {
    final scope = currentNode is FocusScopeNode
        ? currentNode
        : currentNode.nearestScope;
    if (scope == null) {
      return null;
    }
    final primary = TvFocusRegion.primaryInScope(scope);
    if (primary != null) {
      final node = primary.resolveEntryNode();
      if (node != null) {
        return node;
      }
    }
    final candidates = _collectCandidates(scope, exclude: null);
    return TvFocusUtils.pickTopLeft(candidates);
  }

  @override
  bool inDirection(FocusNode currentNode, TraversalDirection direction) {
    if (currentNode is FocusScopeNode) {
      return TvFocusUtils.focusFirst(currentNode);
    }
    final scope = currentNode.nearestScope;
    if (scope == null) {
      return false;
    }
    final session = _sessionFor(scope);
    if (session.pendingDirection != null) {
      final sameMove =
          session.pendingDirection == direction &&
          identical(session.pendingFrom?.target, currentNode) &&
          DateTime.now().difference(session.pendingSince!) < _pendingTimeout;
      if (sameMove) {
        session.queuedMoves = math.min(
          session.queuedMoves + 1,
          _maxQueuedMoves,
        );
        return true;
      }
      session.clearPending();
    }
    session.generation++;
    return _move(scope, session, currentNode, direction);
  }

  /// 执行一次移动；[retry] 为 true 时是滚动构建后的重试，只在列表/视口内查找，
  /// 找不到就停在原处（再按一次才会离开列表），保证行为可预期。
  bool _move(
    FocusScopeNode scope,
    _TraversalSession session,
    FocusNode currentNode,
    TraversalDirection direction, {
    bool retry = false,
  }) {
    final originRect = TvFocusUtils.rectOf(currentNode);
    if (originRect == null || originRect.isEmpty) {
      return TvFocusUtils.focusFirst(scope);
    }

    final axis = TvFocusUtils.axisOf(direction);
    // 同一轴连续移动时保留基准锚点坐标；换方向或外部切焦时重置锚点
    if (!identical(session.lastNode?.target, currentNode) ||
        session.anchorAxis != axis ||
        session.anchorCoord == null) {
      session
        ..anchorAxis = axis
        ..anchorCoord = TvFocusUtils.crossCenter(originRect, axis);
    }
    final anchorCoord = session.anchorCoord!;

    final currentRegion = TvFocusRegion.of(currentNode);
    final allCandidates = _collectCandidates(
      scope,
      exclude: currentNode,
      scrollableViewports: TvFocusUtils.scrollableViewportsOf(
        currentNode,
        direction,
      ),
    );
    final inRegion = currentRegion == null
        ? allCandidates
        : [
            for (final node in allCandidates)
              if (currentRegion.containsNode(node)) node,
          ];

    void commit(FocusNode target) => _commitFocus(
      target,
      session: session,
      axis: axis,
      anchorCoord: anchorCoord,
    );

    bool scrollThenRetry(ScrollableState scrollable, double delta) {
      if (!retry) {
        _deferMove(
          scope,
          session,
          currentNode,
          direction,
          TvFocusScroll.scrollBy(scrollable, delta),
        );
      }
      return true;
    }

    // 1. 列表/网格内按索引移动
    switch (TvSliverNavigator.navigate(
      current: currentNode,
      originRect: originRect,
      direction: direction,
      anchorCoord: anchorCoord,
      candidates: inRegion,
    )) {
      case TvSliverFocus(:final target):
        commit(target);
        return true;
      case TvSliverScroll(:final scrollable, :final delta):
        return scrollThenRetry(scrollable, delta);
      case null:
    }

    // 2. 同一可滚视口内按方向选取（跨 sliver，如列表头部按钮 ↔ 网格首行）
    final currentVp = TvFocusUtils.nearestScrollableViewportOf(
      currentNode,
      axis: axis,
    );
    if (currentVp != null) {
      final vpTarget = TvFocusUtils.pickInDirection(
        originRect: originRect,
        candidates: [
          for (final node in inRegion)
            if (_isDescendantOfRenderObject(node, currentVp.viewport)) node,
        ],
        direction: direction,
        anchorCoord: anchorCoord,
      );
      if (vpTarget != null) {
        commit(vpTarget);
        return true;
      }
      // 视口内暂无目标但沿该方向仍有内容（如加载更多的底部）：先滚出一段再重试
      final delta = _revealStep(currentVp.scrollable, direction, originRect);
      if (delta != null) {
        return scrollThenRetry(currentVp.scrollable, delta);
      }
    }

    if (retry) {
      return true;
    }

    // 3. 同一焦点区域内的其余控件
    if (currentRegion != null) {
      final regionTarget = TvFocusUtils.pickInDirection(
        originRect: originRect,
        candidates: inRegion,
        direction: direction,
        anchorCoord: anchorCoord,
      );
      if (regionTarget != null) {
        commit(regionTarget);
        return true;
      }
    }

    // 4. 区域边界跳转与边界锁（自内向外逐层检查嵌套区域，如 homeContent -> mainBody）
    for (final region in TvFocusRegion.ancestorsOf(currentNode)) {
      for (final targetId in region.neighborIds(direction)) {
        final entry = TvFocusRegion.findInScope(
          scope,
          targetId,
        )?.resolveEntryNode(fromDirection: direction, anchorCoord: anchorCoord);
        if (entry != null && !identical(entry, currentNode)) {
          _commitCrossRegionFocus(entry, session: session);
          return true;
        }
      }
      if (region.isTrapped(direction)) {
        // 明确锁住边界，避免焦点从列表底/右侧斜跳到侧边栏等无关区域
        return true;
      }
    }

    // 5. 跨区/无分区兜底（弹窗、设置页、详情子页等通用页面）
    final fallbackTarget = TvFocusUtils.pickInDirection(
      originRect: originRect,
      candidates: allCandidates,
      direction: direction,
      anchorCoord: anchorCoord,
    );
    if (fallbackTarget == null) {
      return false;
    }

    final targetRegion = TvFocusRegion.of(fallbackTarget);
    if (targetRegion != null && !identical(targetRegion, currentRegion)) {
      if (targetRegion.widget.entryMode == TvRegionEntryMode.activeOrRemember) {
        final resolved = targetRegion.resolveEntryNode(
          fromDirection: direction,
          anchorCoord: anchorCoord,
        );
        if (resolved != null && !identical(resolved, currentNode)) {
          _commitCrossRegionFocus(resolved, session: session);
          return true;
        }
      }
      _commitCrossRegionFocus(fallbackTarget, session: session);
      return true;
    }

    commit(fallbackTarget);
    return true;
  }

  void _commitFocus(
    FocusNode target, {
    required _TraversalSession session,
    required Axis axis,
    required double anchorCoord,
  }) {
    session
      ..anchorAxis = axis
      ..anchorCoord = anchorCoord
      ..lastNode = WeakReference<FocusNode>(target);
    target.requestFocus();
    TvFocusScroll.reveal(target);
  }

  void _commitCrossRegionFocus(
    FocusNode target, {
    required _TraversalSession session,
  }) {
    session.resetAnchor();
    target.requestFocus();
    TvFocusScroll.reveal(target);
  }

  /// 滚动结束后在原焦点上重试这次移动，再依次执行期间排队的同向按键。
  void _deferMove(
    FocusScopeNode scope,
    _TraversalSession session,
    FocusNode from,
    TraversalDirection direction,
    Future<void> scrolling,
  ) {
    final generation = session.generation;
    session
      ..pendingDirection = direction
      ..pendingFrom = WeakReference<FocusNode>(from)
      ..pendingSince = DateTime.now();
    scrolling.whenComplete(() {
      WidgetsBinding.instance
        ..addPostFrameCallback((_) {
          if (session.generation != generation ||
              !identical(session.pendingFrom?.target, from)) {
            return;
          }
          var remaining = session.queuedMoves;
          session.clearPending();
          if (from.context?.mounted != true ||
              !identical(FocusManager.instance.primaryFocus, from)) {
            return;
          }
          _move(scope, session, from, direction, retry: true);
          // requestFocus 在微任务里才生效，这里用本次提交的目标作为下一步起点
          var previous = from;
          while (remaining > 0 && session.pendingDirection == null) {
            final next = session.lastNode?.target;
            if (next == null ||
                identical(next, previous) ||
                next.context?.mounted != true) {
              break;
            }
            remaining--;
            previous = next;
            session.generation++;
            _move(scope, session, next, direction);
          }
          if (session.pendingDirection != null) {
            session.queuedMoves = math.min(
              session.queuedMoves + remaining,
              _maxQueuedMoves,
            );
          }
        })
        ..scheduleFrame();
    });
  }

  /// 视口内暂无目标时“先滚一段”的距离：约一项或 30% 视口；剩余内容不足时返回 null。
  static double? _revealStep(
    ScrollableState scrollable,
    TraversalDirection direction,
    Rect originRect,
  ) {
    final pos = scrollable.position;
    if (!pos.hasPixels ||
        !pos.hasContentDimensions ||
        !pos.hasViewportDimension) {
      return null;
    }
    final forward = _isForwardScroll(scrollable.axisDirection, direction);
    if (forward == null) {
      return null;
    }
    final remaining = forward
        ? pos.maxScrollExtent - pos.pixels
        : pos.pixels - pos.minScrollExtent;
    if (remaining <= _minRemainingToReveal) {
      return null;
    }
    final itemExtent = TvFocusUtils.axisOf(direction) == Axis.vertical
        ? originRect.height
        : originRect.width;
    final step = math.min(
      remaining,
      math.max(itemExtent, pos.viewportDimension * 0.3),
    );
    return forward ? step : -step;
  }

  static bool? _isForwardScroll(
    AxisDirection axisDirection,
    TraversalDirection direction,
  ) => switch ((axisDirection, direction)) {
    (AxisDirection.down, TraversalDirection.down) => true,
    (AxisDirection.down, TraversalDirection.up) => false,
    (AxisDirection.up, TraversalDirection.up) => true,
    (AxisDirection.up, TraversalDirection.down) => false,
    (AxisDirection.right, TraversalDirection.right) => true,
    (AxisDirection.right, TraversalDirection.left) => false,
    (AxisDirection.left, TraversalDirection.left) => true,
    (AxisDirection.left, TraversalDirection.right) => false,
    _ => null,
  };

  static List<FocusNode> _collectCandidates(
    FocusScopeNode scope, {
    required FocusNode? exclude,
    Set<RenderAbstractViewport> scrollableViewports = const {},
  }) {
    final excludeAncestors = exclude?.ancestors.toSet();
    final result = <FocusNode>[];
    for (final node in scope.traversalDescendants) {
      if (node is FocusScopeNode || !node.canRequestFocus) {
        continue;
      }
      if (identical(node, exclude)) {
        continue;
      }
      if (excludeAncestors != null && excludeAncestors.contains(node)) {
        continue;
      }
      final rect = TvFocusUtils.rectOf(node);
      if (rect == null || rect.isEmpty || TvFocusUtils.isContainerRect(rect)) {
        continue;
      }
      if (!TvFocusUtils.isReachable(
        node,
        scrollableViewports: scrollableViewports,
      )) {
        continue;
      }
      result.add(node);
    }
    return result;
  }

  static bool _isDescendantOfRenderObject(
    FocusNode node,
    RenderObject ancestor,
  ) {
    RenderObject? ro = node.context?.findRenderObject();
    while (ro != null) {
      if (identical(ro, ancestor)) {
        return true;
      }
      ro = ro.parent;
    }
    return false;
  }
}
