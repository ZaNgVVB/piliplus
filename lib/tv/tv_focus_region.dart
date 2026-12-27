import 'dart:math' as math;

import 'package:PiliPlus/tv/tv_focus_utils.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:flutter/widgets.dart';

/// 标准电视焦点区域标识，用于跨区跳转和焦点记忆。
abstract final class TvRegionId {
  static const String mainSidebar = 'main_sidebar';
  static const String mainBody = 'main_body';
  static const String homeTabs = 'home_tabs';
  static const String homeContent = 'home_content';
  static const String videoPlayer = 'video_player';
  static const String videoIntro = 'video_intro';
  static const String videoSideTabs = 'video_side_tabs';
  static const String videoSideContent = 'video_side_content';
  static const String playerTopBar = 'player_top_bar';
  static const String playerProgress = 'player_progress';
  static const String playerBottomBar = 'player_bottom_bar';
}

/// 焦点从外部进入区域时的落点策略。
enum TvRegionEntryMode {
  /// 优先恢复该区域上次聚焦的可见节点，否则取区域内左上角首项。
  rememberOrTopLeft,

  /// 优先按移动锚点坐标落在进入边缘最近的节点（如播放条顶栏/底栏对齐）。
  nearestEdge,

  /// 优先调用 [TvFocusRegion.entryResolver] 定位当前激活项（如侧边栏/TabBar）。
  activeOrRemember,
}

typedef TvRegionEntryResolver = FocusNode? Function(List<FocusNode> nodes);

/// 轻量的电视焦点区域：负责区域边界、跨区邻接映射与焦点记忆。
///
/// 非电视设备下直接透传 [child]，无额外节点开销。
class TvFocusRegion extends StatefulWidget {
  const TvFocusRegion({
    super.key,
    required this.id,
    required this.child,
    this.isPrimary = false,
    this.rememberFocus = true,
    this.entryMode = TvRegionEntryMode.rememberOrTopLeft,
    this.entryResolver,
    this.upRegionIds = const <String>[],
    this.downRegionIds = const <String>[],
    this.leftRegionIds = const <String>[],
    this.rightRegionIds = const <String>[],
    this.trapUp = false,
    this.trapDown = false,
    this.trapLeft = false,
    this.trapRight = false,
  });

  /// 供单元测试在非 Android 环境启用区域逻辑。
  @visibleForTesting
  static bool? debugForceEnabled;

  static bool get _isEnabled => debugForceEnabled ?? PlatformUtils.isTV;

  final String id;
  final Widget child;

  /// 页面/作用域自动聚焦时的主内容区标记。
  final bool isPrimary;

  /// 是否记住上次在该区域停留的焦点节点。
  final bool rememberFocus;

  final TvRegionEntryMode entryMode;
  final TvRegionEntryResolver? entryResolver;

  /// 到达区域边界时按顺序尝试跳转的目标区域 ID。
  final List<String> upRegionIds;
  final List<String> downRegionIds;
  final List<String> leftRegionIds;
  final List<String> rightRegionIds;

  /// 到达边界且无目标区域时是否锁在当前区域内，防止焦点斜飞到无关面板。
  final bool trapUp;
  final bool trapDown;
  final bool trapLeft;
  final bool trapRight;

  /// 水平排列控件（如 TabBar）按当前选中索引解析落点。
  static TvRegionEntryResolver horizontalIndex(ValueGetter<int> indexGetter) {
    return (List<FocusNode> nodes) {
      if (nodes.isEmpty) {
        return null;
      }
      final sorted = List<FocusNode>.of(nodes)
        ..sort((a, b) {
          final ra = TvFocusUtils.rectOf(a);
          final rb = TvFocusUtils.rectOf(b);
          if (ra == null || rb == null) {
            return 0;
          }
          return ra.left.compareTo(rb.left);
        });
      final idx = indexGetter().clamp(0, sorted.length - 1);
      return sorted[idx];
    };
  }

  /// 垂直侧边栏顶部有头像/搜索、底部是导航项时，按尾部 [countGetter] 项中的索引解析。
  static TvRegionEntryResolver tailVerticalIndex({
    required ValueGetter<int> indexGetter,
    required ValueGetter<int> countGetter,
  }) {
    return (List<FocusNode> nodes) {
      if (nodes.isEmpty) {
        return null;
      }
      final sorted = List<FocusNode>.of(nodes)
        ..sort((a, b) {
          final ra = TvFocusUtils.rectOf(a);
          final rb = TvFocusUtils.rectOf(b);
          if (ra == null || rb == null) {
            return 0;
          }
          return ra.top.compareTo(rb.top);
        });
      final count = countGetter();
      final base = math.max(0, sorted.length - count);
      final idx = (base + indexGetter()).clamp(0, sorted.length - 1);
      return sorted[idx];
    };
  }

  static final Expando<TvFocusRegionState> _byNode =
      Expando<TvFocusRegionState>('TvFocusRegion');

  static final Map<FocusScopeNode, Set<TvFocusRegionState>> _byScope =
      <FocusScopeNode, Set<TvFocusRegionState>>{};

  /// 返回包含 [node] 的最内层区域。
  static TvFocusRegionState? of(FocusNode? node) {
    if (node == null) {
      return null;
    }
    final direct = _byNode[node];
    if (direct != null) {
      return direct;
    }
    for (final ancestor in node.ancestors) {
      final region = _byNode[ancestor];
      if (region != null) {
        return region;
      }
    }
    return null;
  }

  /// 返回包含 [node] 的所有区域（从内到外）。
  static List<TvFocusRegionState> ancestorsOf(FocusNode? node) {
    if (node == null) {
      return const <TvFocusRegionState>[];
    }
    final result = <TvFocusRegionState>[];
    final direct = _byNode[node];
    if (direct != null) {
      result.add(direct);
    }
    for (final ancestor in node.ancestors) {
      final region = _byNode[ancestor];
      if (region != null) {
        result.add(region);
      }
    }
    return result;
  }

  /// 在焦点切换时更新所有祖先区域的记忆节点。
  static void recordFocus(FocusNode? node) {
    if (node == null || node is FocusScopeNode) {
      return;
    }
    final rect = TvFocusUtils.rectOf(node);
    if (rect == null || rect.isEmpty || TvFocusUtils.isContainerRect(rect)) {
      return;
    }
    for (final region in ancestorsOf(node)) {
      region._remember(node);
    }
  }

  /// 在 [scope] 中按 [id] 查找当前存在可达节点的区域。
  static TvFocusRegionState? findInScope(FocusScopeNode scope, String id) {
    final regions = _byScope[scope];
    if (regions == null || regions.isEmpty) {
      return null;
    }
    TvFocusRegionState? fallback;
    for (final region in regions) {
      if (!region.mounted || region.widget.id != id) {
        continue;
      }
      if (region.hasReachableNode) {
        return region;
      }
      fallback ??= region;
    }
    return fallback;
  }

  /// 返回 [scope] 内最具体（最深层）且有可达节点的主区域。
  static TvFocusRegionState? primaryInScope(FocusScopeNode scope) {
    final regions = _byScope[scope];
    if (regions == null || regions.isEmpty) {
      return null;
    }
    TvFocusRegionState? best;
    var bestDepth = -1;
    for (final region in regions) {
      if (!region.mounted || !region.widget.isPrimary) {
        continue;
      }
      if (!region.hasReachableNode) {
        continue;
      }
      final depth = region.focusDepth;
      if (depth > bestDepth) {
        best = region;
        bestDepth = depth;
      }
    }
    return best;
  }

  /// 主动将焦点切入 [scope] 中的指定区域。
  static bool focusInScope(
    FocusScopeNode scope,
    String id, {
    TraversalDirection? fromDirection,
    double? anchorCoord,
  }) {
    final region = findInScope(scope, id);
    if (region == null) {
      return false;
    }
    final target = region.resolveEntryNode(
      fromDirection: fromDirection,
      anchorCoord: anchorCoord,
    );
    if (target == null) {
      return false;
    }
    target.requestFocus();
    return true;
  }

  @override
  State<TvFocusRegion> createState() => TvFocusRegionState();
}

class TvFocusRegionState extends State<TvFocusRegion> {
  late final FocusNode _regionNode = FocusNode(
    debugLabel: 'TvRegion:${widget.id}',
    canRequestFocus: false,
    skipTraversal: true,
  );

  FocusScopeNode? _scope;
  WeakReference<FocusNode>? _lastFocused;

  String get id => widget.id;

  FocusNode get regionNode => _regionNode;

  int get focusDepth {
    var depth = 0;
    for (final _ in _regionNode.ancestors) {
      depth++;
    }
    return depth;
  }

  @override
  void initState() {
    super.initState();
    TvFocusRegion._byNode[_regionNode] = this;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TvFocusRegion._isEnabled) {
      _unregister();
      return;
    }
    final scope = FocusScope.of(context);
    if (!identical(scope, _scope)) {
      _unregister();
      _scope = scope;
      TvFocusRegion._byScope
          .putIfAbsent(scope, () => <TvFocusRegionState>{})
          .add(this);
    }
  }

  void _unregister() {
    final scope = _scope;
    if (scope != null) {
      final set = TvFocusRegion._byScope[scope];
      if (set != null) {
        set.remove(this);
        if (set.isEmpty) {
          TvFocusRegion._byScope.remove(scope);
        }
      }
      _scope = null;
    }
  }

  @override
  void dispose() {
    _unregister();
    _regionNode.dispose();
    super.dispose();
  }

  void _remember(FocusNode node) {
    if (widget.rememberFocus) {
      _lastFocused = WeakReference<FocusNode>(node);
    }
  }

  /// 清空该区域记忆的焦点（例如 Tab / 数据源彻底刷新时可按需调用）。
  void clearMemory() {
    _lastFocused = null;
  }

  bool containsNode(FocusNode node) {
    if (identical(node, _regionNode)) {
      return true;
    }
    for (final ancestor in node.ancestors) {
      if (identical(ancestor, _regionNode)) {
        return true;
      }
    }
    return false;
  }

  List<String> neighborIds(TraversalDirection direction) => switch (direction) {
    TraversalDirection.up => widget.upRegionIds,
    TraversalDirection.down => widget.downRegionIds,
    TraversalDirection.left => widget.leftRegionIds,
    TraversalDirection.right => widget.rightRegionIds,
  };

  bool isTrapped(TraversalDirection direction) => switch (direction) {
    TraversalDirection.up => widget.trapUp,
    TraversalDirection.down => widget.trapDown,
    TraversalDirection.left => widget.trapLeft,
    TraversalDirection.right => widget.trapRight,
  };

  /// 收集区域内当前可见、可聚焦的非容器叶子节点。
  List<FocusNode> reachableNodes() {
    final result = <FocusNode>[];
    for (final node in _regionNode.traversalDescendants) {
      if (node is FocusScopeNode || !node.canRequestFocus) {
        continue;
      }
      final rect = TvFocusUtils.rectOf(node);
      if (rect == null || rect.isEmpty || TvFocusUtils.isContainerRect(rect)) {
        continue;
      }
      if (TvFocusUtils.isReachable(node)) {
        result.add(node);
      }
    }
    return result;
  }

  bool get hasReachableNode {
    for (final node in _regionNode.traversalDescendants) {
      if (node is FocusScopeNode || !node.canRequestFocus) {
        continue;
      }
      final rect = TvFocusUtils.rectOf(node);
      if (rect == null || rect.isEmpty || TvFocusUtils.isContainerRect(rect)) {
        continue;
      }
      if (TvFocusUtils.isReachable(node)) {
        return true;
      }
    }
    return false;
  }

  FocusNode? _validRememberedNode() {
    final node = _lastFocused?.target;
    if (node == null ||
        node is FocusScopeNode ||
        node.context == null ||
        !node.canRequestFocus ||
        node.skipTraversal) {
      return null;
    }
    if (!containsNode(node)) {
      return null;
    }
    final rect = TvFocusUtils.rectOf(node);
    if (rect == null || rect.isEmpty || TvFocusUtils.isContainerRect(rect)) {
      return null;
    }
    if (!TvFocusUtils.isReachable(node)) {
      return null;
    }
    return node;
  }

  /// 查找位于当前区域内部的更深层主区域（如 mainBody 内的 homeContent）。
  TvFocusRegionState? _innerPrimaryRegion() {
    final scope = _scope;
    if (scope == null) {
      return null;
    }
    final regions = TvFocusRegion._byScope[scope];
    if (regions == null) {
      return null;
    }
    TvFocusRegionState? best;
    var bestDepth = focusDepth;
    for (final region in regions) {
      if (identical(region, this) ||
          !region.mounted ||
          !region.widget.isPrimary) {
        continue;
      }
      if (!containsNode(region._regionNode) || !region.hasReachableNode) {
        continue;
      }
      final depth = region.focusDepth;
      if (depth > bestDepth) {
        best = region;
        bestDepth = depth;
      }
    }
    return best;
  }

  /// 根据区域配置决定进入本区域时的落点节点。
  FocusNode? resolveEntryNode({
    TraversalDirection? fromDirection,
    double? anchorCoord,
  }) {
    final nodes = reachableNodes();
    if (nodes.isEmpty) {
      return null;
    }

    if (widget.entryMode == TvRegionEntryMode.activeOrRemember &&
        widget.entryResolver != null) {
      final resolved = widget.entryResolver!(nodes);
      if (resolved != null && TvFocusUtils.isReachable(resolved)) {
        return resolved;
      }
    }

    if (widget.entryMode == TvRegionEntryMode.nearestEdge &&
        fromDirection != null &&
        anchorCoord != null) {
      return TvFocusUtils.pickEntryNode(nodes, fromDirection, anchorCoord);
    }

    if (widget.rememberFocus) {
      final remembered = _validRememberedNode();
      if (remembered != null) {
        return remembered;
      }
    }

    if (widget.entryResolver != null) {
      final resolved = widget.entryResolver!(nodes);
      if (resolved != null && TvFocusUtils.isReachable(resolved)) {
        return resolved;
      }
    }

    final innerPrimary = _innerPrimaryRegion();
    if (innerPrimary != null) {
      final inner = innerPrimary.resolveEntryNode(
        fromDirection: fromDirection,
        anchorCoord: anchorCoord,
      );
      if (inner != null) {
        return inner;
      }
    }

    return TvFocusUtils.pickTopLeft(nodes);
  }

  @override
  Widget build(BuildContext context) {
    if (!TvFocusRegion._isEnabled) {
      return widget.child;
    }
    return Focus(
      focusNode: _regionNode,
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      child: widget.child,
    );
  }
}
