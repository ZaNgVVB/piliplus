import 'dart:math' as math;

import 'package:PiliPlus/tv/tv_focus_utils.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart'
    show RenderSliverMasonryGrid, SliverMasonryGridParentData;

/// [TvSliverNavigator.navigate] 的结果；返回 null 表示各层都已到达边界。
sealed class TvSliverMove {
  const TvSliverMove();
}

/// 目标项已构建，直接落焦。
final class TvSliverFocus extends TvSliverMove {
  const TvSliverFocus(this.target);

  final FocusNode target;
}

/// 目标项还没构建（超出缓存区）：先把 [scrollable] 滚动 [delta]，构建后再导航一次。
final class TvSliverScroll extends TvSliverMove {
  const TvSliverScroll(this.scrollable, this.delta);

  final ScrollableState scrollable;
  final double delta;
}

/// 焦点所在的一层列表/网格：[sliver] 的第 [index] 项 [item]。
final class _Level {
  const _Level(
    this.sliver,
    this.item,
    this.index,
    this.childCount,
    this.scrollable,
  );

  final RenderSliverMultiBoxAdaptor sliver;
  final RenderBox item;
  final int index;
  final int? childCount;
  final ScrollableState scrollable;
}

/// 列表/网格内按“第几项”移动焦点，不在屏幕坐标上找最近邻：
///
/// - SliverList / ListView：主轴方向前后一项，次轴方向视为边界；
/// - SliverGrid / GridView：用 [SliverGridLayout] 算出相邻行，再按锚点列落位，
///   与卡片尺寸、滚动中的瞬时坐标无关；目标行未构建时也能算出精确的滚动距离；
/// - SliverMasonryGrid（瀑布流）：主轴按 crossAxisIndex 锁列；
/// - 项内有多个可聚焦控件（如评论的点赞/回复）时先在项内移动；
/// - 没有可聚焦控件的项（分隔线、分组标题）自动跳过；
/// - PageView / TabBarView 的页不参与（其他页不可见）。
///
/// 从最内层向外逐层尝试（如横向卡片行 → 外层纵向列表）。
abstract final class TvSliverNavigator {
  static const int _maxSkippedItems = 12;
  static const int _maxRowLength = 64;

  /// [candidates] 是当前可落焦的节点（已按作用域、区域、可达性过滤）。
  static TvSliverMove? navigate({
    required FocusNode current,
    required Rect originRect,
    required TraversalDirection direction,
    required double anchorCoord,
    required Iterable<FocusNode> candidates,
  }) {
    final levels = _levelsOf(current);
    if (levels.isEmpty) {
      return null;
    }
    final renderObjects = <FocusNode, RenderObject>{
      for (final node in candidates) node: ?node.context?.findRenderObject(),
    };
    for (final level in levels) {
      final inItem = TvFocusUtils.pickInDirection(
        originRect: originRect,
        candidates: _nodesIn(level.item, renderObjects),
        direction: direction,
        anchorCoord: anchorCoord,
      );
      if (inItem != null) {
        return TvSliverFocus(inItem);
      }
      final move = _moveByIndex(level, direction, anchorCoord, renderObjects);
      if (move != null) {
        return move;
      }
    }
    return null;
  }

  /// 焦点所在的各层列表/网格，由内向外。
  static List<_Level> _levelsOf(FocusNode node) {
    final context = node.context;
    final ro = context?.findRenderObject();
    if (context == null || ro == null || !ro.attached) {
      return const [];
    }
    final items = <RenderSliverMultiBoxAdaptor, RenderBox>{};
    RenderObject child = ro;
    RenderObject? parent = child.parent;
    while (parent != null) {
      if (parent is RenderSliverMultiBoxAdaptor && child is RenderBox) {
        items[parent] = child;
      }
      child = parent;
      parent = parent.parent;
    }
    if (items.isEmpty) {
      return const [];
    }
    final levels = <_Level>[];
    context.visitAncestorElements((element) {
      if (element is SliverMultiBoxAdaptorElement) {
        final sliver = element.renderObject;
        final item = items[sliver];
        if (item != null &&
            sliver is! RenderSliverFillViewport &&
            sliver.geometry != null) {
          final scrollable = element.findAncestorStateOfType<ScrollableState>();
          final index = _indexOf(item);
          if (scrollable != null &&
              scrollable.position is! PageMetrics &&
              index != null) {
            levels.add(
              _Level(
                sliver,
                item,
                index,
                element.estimatedChildCount,
                scrollable,
              ),
            );
          }
        }
      }
      return levels.length < items.length;
    });
    return levels;
  }

  static int? _indexOf(RenderBox box) => switch (box.parentData) {
    SliverMultiBoxAdaptorParentData(:final index) => index,
    _ => null,
  };

  static Iterable<FocusNode> _nodesIn(
    RenderBox item,
    Map<FocusNode, RenderObject> renderObjects,
  ) sync* {
    for (final MapEntry(key: node, value: ro) in renderObjects.entries) {
      for (RenderObject? r = ro; r != null; r = r.parent) {
        if (identical(r, item)) {
          yield node;
          break;
        }
      }
    }
  }

  /// 方向键相对 sliver 的移动：`main` 为 ±1 表示索引增减；为 0 时是次轴移动，
  /// `cross` 为 +1 表示次轴偏移增大（纵向列表的右、横向列表的下）。
  static ({int main, int cross}) _stepOf(
    SliverConstraints constraints,
    TraversalDirection direction,
  ) {
    final axisDirection = applyGrowthDirectionToAxisDirection(
      constraints.axisDirection,
      constraints.growthDirection,
    );
    return switch ((axisDirection, direction)) {
      (AxisDirection.down, TraversalDirection.down) ||
      (AxisDirection.up, TraversalDirection.up) ||
      (AxisDirection.right, TraversalDirection.right) ||
      (AxisDirection.left, TraversalDirection.left) => (main: 1, cross: 0),
      (AxisDirection.down, TraversalDirection.up) ||
      (AxisDirection.up, TraversalDirection.down) ||
      (AxisDirection.right, TraversalDirection.left) ||
      (AxisDirection.left, TraversalDirection.right) => (main: -1, cross: 0),
      (_, TraversalDirection.right || TraversalDirection.down) => (
        main: 0,
        cross: 1,
      ),
      (_, TraversalDirection.left || TraversalDirection.up) => (
        main: 0,
        cross: -1,
      ),
    };
  }

  static TvSliverMove? _moveByIndex(
    _Level level,
    TraversalDirection direction,
    double anchorCoord,
    Map<FocusNode, RenderObject> renderObjects,
  ) {
    final sliver = level.sliver;
    final constraints = sliver.constraints;
    final step = _stepOf(constraints, direction);
    final children = <int, RenderBox>{};
    for (var c = sliver.firstChild; c != null; c = sliver.childAfter(c)) {
      if (_indexOf(c) case final index?) {
        children[index] = c;
      }
    }
    final count = level.childCount ?? children.keys.fold<int>(-1, math.max) + 1;
    final gridLayout = sliver is RenderSliverGrid
        ? sliver.gridDelegate.getLayout(constraints)
        : null;

    var from = level.index;
    for (var hop = 0; hop < _maxSkippedItems; hop++) {
      final int? target;
      final double scrollDelta;
      if (gridLayout != null) {
        target = _gridTarget(gridLayout, level, from, count, step, anchorCoord);
        scrollDelta = target == null
            ? 0
            : gridLayout.getGeometryForChildIndex(target).scrollOffset -
                  gridLayout.getGeometryForChildIndex(from).scrollOffset;
      } else if (sliver is RenderSliverMasonryGrid) {
        // 瀑布流只在已构建的项里锁列；没有同列项时交给视口内几何兜底
        target = _masonryTarget(children, from, step.main);
        scrollDelta = 0;
      } else {
        final t = from + step.main;
        target = step.main == 0 || t < 0 || t >= count ? null : t;
        final fromBox = children[from];
        scrollDelta = fromBox == null
            ? 0
            : step.main * _mainExtentOf(fromBox, constraints.axis);
      }
      if (target == null) {
        return null;
      }
      final child = children[target];
      if (child == null) {
        if (scrollDelta == 0) {
          return null;
        }
        // sliver 的滚动偏移与 ScrollPosition 同向，反向增长（center 之前）时取反
        final reverse = constraints.growthDirection == GrowthDirection.reverse;
        return TvSliverScroll(
          level.scrollable,
          reverse ? -scrollDelta : scrollDelta,
        );
      }
      final entry = TvFocusUtils.pickEntryNode(
        _nodesIn(child, renderObjects),
        direction,
        anchorCoord,
      );
      if (entry != null) {
        return TvSliverFocus(entry);
      }
      from = target;
    }
    return null;
  }

  static double _mainExtentOf(RenderBox box, Axis axis) => switch (axis) {
    Axis.vertical => box.size.height,
    Axis.horizontal => box.size.width,
  };

  /// 网格：次轴移动取同一行的相邻项；主轴移动取相邻行中最接近锚点列的项。
  static int? _gridTarget(
    SliverGridLayout layout,
    _Level level,
    int from,
    int count,
    ({int main, int cross}) step,
    double anchorCoord,
  ) {
    SliverGridGeometry geo(int i) => layout.getGeometryForChildIndex(i);
    bool sameRow(int i, double rowOffset) =>
        (geo(i).scrollOffset - rowOffset).abs() < 0.5;
    (int, int) rowOf(int i) {
      final offset = geo(i).scrollOffset;
      var start = i;
      var end = i;
      while (start > 0 &&
          i - start < _maxRowLength &&
          sameRow(start - 1, offset)) {
        start--;
      }
      while (end < count - 1 &&
          end - i < _maxRowLength &&
          sameRow(end + 1, offset)) {
        end++;
      }
      return (start, end);
    }

    if (from < 0 || from >= count) {
      return null;
    }
    final (start, end) = rowOf(from);
    if (step.main == 0) {
      final current = geo(from).crossAxisOffset;
      int? best;
      var bestDist = double.infinity;
      for (var i = start; i <= end; i++) {
        final dist = (geo(i).crossAxisOffset - current) * step.cross;
        if (dist > 0.5 && dist < bestDist) {
          best = i;
          bestDist = dist;
        }
      }
      return best;
    }

    final first = step.main > 0 ? end + 1 : start - 1;
    if (first < 0 || first >= count) {
      return null;
    }
    final (rowStart, rowEnd) = rowOf(first);

    // 以当前项的实际位置把网格局部的次轴偏移换算成全局坐标（兼容界面缩放）
    final vertical = level.sliver.constraints.axis == Axis.vertical;
    final origin = geo(level.index);
    final rect = TvFocusUtils.globalRectOf(level.item);
    final crossStart = vertical ? rect.left : rect.top;
    final crossExtent = vertical ? rect.width : rect.height;
    final scale = origin.crossAxisExtent > 0
        ? crossExtent / origin.crossAxisExtent
        : 1.0;
    final base = crossStart - origin.crossAxisOffset * scale;

    var best = rowStart;
    var bestDist = double.infinity;
    for (var i = rowStart; i <= rowEnd; i++) {
      final g = geo(i);
      final center = base + (g.crossAxisOffset + g.crossAxisExtent / 2) * scale;
      final dist = (center - anchorCoord).abs();
      if (dist < bestDist) {
        best = i;
        bestDist = dist;
      }
    }
    return best;
  }

  /// 瀑布流：主轴方向取同一列中相邻的已构建项。
  static int? _masonryTarget(
    Map<int, RenderBox> children,
    int from,
    int mainStep,
  ) {
    int? columnOf(RenderBox? box) => switch (box?.parentData) {
      SliverMasonryGridParentData(:final crossAxisIndex) => crossAxisIndex,
      _ => null,
    };
    final column = columnOf(children[from]);
    if (mainStep == 0 || column == null) {
      return null;
    }
    final indices =
        children.keys.where((i) => mainStep > 0 ? i > from : i < from).toList()
          ..sort();
    for (final i in mainStep > 0 ? indices : indices.reversed) {
      if (columnOf(children[i]) == column) {
        return i;
      }
    }
    return null;
  }
}
