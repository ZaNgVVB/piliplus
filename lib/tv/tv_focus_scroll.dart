import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

typedef _ScrollLevel = ({
  RenderAbstractViewport viewport,
  ScrollableState scrollable,
  RenderBox? item,
});

/// 遥控器落焦后的滚动策略：焦点位置固定、内容匀速滚动。
///
/// 对焦点所在的每一层可滚视口（PageView/TabBarView 除外）：
/// - 焦点位于列表/网格项内且该项不超过视口 [_maxPivotItemRatio]：
///   把项中心对齐视口中线（pivot），每移动一项内容恰好滚一项，焦点框基本不动；
///   首尾受滚动范围夹紧，焦点自然走向边缘（同 Android TV Leanback 的窗口对齐）。
/// - 其他控件（列表头部按钮、SingleChildScrollView 内容、超长项内部）：
///   只滚动到完整露出并留出边距所需的最小距离，不做整段跳跃。
abstract final class TvFocusScroll {
  static const Duration duration = Duration(milliseconds: 180);
  static const double _pivotAlignment = 0.5;
  static const double _maxPivotItemRatio = 0.8;

  static void reveal(FocusNode node) {
    final context = node.context;
    final target = context?.findRenderObject();
    if (context == null || target == null || !target.attached) {
      return;
    }
    // 同一滚动轴只滚动最内层需要滚动的视口：外层同轴视口（如 NestedScrollView 的
    // 外层、嵌套的 SingleChildScrollView）再发起动画会打断内层的对齐
    final scrolledAxes = <Axis>{};
    for (final level in _levelsOf(context, target)) {
      final axis = axisDirectionToAxis(level.scrollable.axisDirection);
      if (scrolledAxes.contains(axis)) {
        continue;
      }
      final pos = level.scrollable.position;
      final offset = _targetOffset(level, target);
      if (offset == null || (offset - pos.pixels).abs() < 1.0) {
        continue;
      }
      scrolledAxes.add(axis);
      pos.animateTo(offset, duration: duration, curve: Curves.easeOutCubic);
    }
  }

  /// 按 [delta] 平滑滚动 [scrollable]（用于先把尚未构建的目标项滚进缓存区）。
  static Future<void> scrollBy(ScrollableState scrollable, double delta) {
    final pos = scrollable.position;
    final target = (pos.pixels + delta)
        .clamp(pos.minScrollExtent, pos.maxScrollExtent)
        .toDouble();
    if ((target - pos.pixels).abs() < 1.0) {
      return Future<void>.value();
    }
    return pos.animateTo(
      target,
      duration: duration,
      curve: Curves.easeOutCubic,
    );
  }

  /// 焦点到所有祖先可滚视口的路径；每层附带路径上直属该视口的列表项。
  static List<_ScrollLevel> _levelsOf(
    BuildContext context,
    RenderObject target,
  ) {
    // 两个视口之间最多只有一层 RenderSliverMultiBoxAdaptor（其子项是 RenderBox，
    // 要再嵌套 sliver 必须先经过新的视口），因此每层最多对应一个列表项
    final items = <RenderAbstractViewport, RenderBox?>{};
    RenderBox? item;
    RenderObject child = target;
    RenderObject? parent = child.parent;
    while (parent != null) {
      if (parent is RenderSliverMultiBoxAdaptor && child is RenderBox) {
        item = child;
      } else if (parent is RenderAbstractViewport) {
        items[parent] = item;
        item = null;
      }
      child = parent;
      parent = parent.parent;
    }
    if (items.isEmpty) {
      return const [];
    }
    final result = <_ScrollLevel>[];
    context.visitAncestorElements((element) {
      if (element is RenderObjectElement) {
        final ro = element.renderObject;
        if (ro is RenderAbstractViewport && items.containsKey(ro)) {
          final scrollable = element.findAncestorStateOfType<ScrollableState>();
          if (scrollable != null && scrollable.position is! PageMetrics) {
            result.add((viewport: ro, scrollable: scrollable, item: items[ro]));
          }
        }
      }
      return result.length < items.length;
    });
    return result;
  }

  static double? _targetOffset(_ScrollLevel level, RenderObject target) {
    final pos = level.scrollable.position;
    if (!pos.hasPixels ||
        !pos.hasContentDimensions ||
        !pos.hasViewportDimension ||
        pos.maxScrollExtent <= pos.minScrollExtent) {
      return null;
    }
    final extent = pos.viewportDimension;
    final item = level.item;
    try {
      final double? offset;
      if (item != null &&
          item.hasSize &&
          _mainExtentOf(item, level.scrollable) <=
              extent * _maxPivotItemRatio) {
        offset = level.viewport.getOffsetToReveal(item, _pivotAlignment).offset;
      } else {
        offset = _minimalReveal(level.viewport, target, pos.pixels, extent);
      }
      return offset?.clamp(pos.minScrollExtent, pos.maxScrollExtent).toDouble();
    } catch (_) {
      // 个别自定义视口不支持 getOffsetToReveal，忽略即可
      return null;
    }
  }

  static double _mainExtentOf(RenderBox box, ScrollableState scrollable) =>
      switch (axisDirectionToAxis(scrollable.axisDirection)) {
        Axis.vertical => box.size.height,
        Axis.horizontal => box.size.width,
      };

  /// 让 [target] 完整露出并留出边距的最小滚动偏移；已满足时返回 null。
  static double? _minimalReveal(
    RenderAbstractViewport viewport,
    RenderObject target,
    double pixels,
    double extent,
  ) {
    final margin = math.min(extent * 0.12, 48.0);
    // 偏移量越大内容越往前沿走：leading 时目标贴前沿，trailing 时目标贴后沿
    final leading = viewport.getOffsetToReveal(target, 0.0).offset;
    final trailing = viewport.getOffsetToReveal(target, 1.0).offset;
    if (leading - trailing < margin * 2) {
      // 目标几乎和视口一样大：对齐前沿
      return (pixels - (leading - margin)).abs() < 1.0
          ? null
          : leading - margin;
    }
    if (pixels < trailing + margin) {
      return trailing + margin;
    }
    if (pixels > leading - margin) {
      return leading - margin;
    }
    return null;
  }
}
