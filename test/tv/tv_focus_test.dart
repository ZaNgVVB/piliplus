import 'package:PiliPlus/tv/tv_focus_region.dart';
import 'package:PiliPlus/tv/tv_focus_utils.dart';
import 'package:PiliPlus/tv/tv_focusable.dart';
import 'package:PiliPlus/tv/tv_shell.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart'
    show MasonryGridView;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  setUp(() {
    TvFocusRegion.debugForceEnabled = true;
    TvFocusable.debugForceEnabled = true;
  });

  tearDown(() {
    TvFocusRegion.debugForceEnabled = null;
    TvFocusable.debugForceEnabled = null;
  });

  group('TvFocusUtils.pickInDirection', () {
    test('网格上下移动严格锁列，跨过宽幅横幅后仍回到原列', () {
      final col0Row0 = FocusNode(debugLabel: 'r0c0');
      final col1Row0 = FocusNode(debugLabel: 'r0c1');
      final col2Row0 = FocusNode(debugLabel: 'r0c2');
      final bannerRow1 = FocusNode(debugLabel: 'banner');
      final col0Row2 = FocusNode(debugLabel: 'r2c0');
      final col1Row2 = FocusNode(debugLabel: 'r2c1');
      final col2Row2 = FocusNode(debugLabel: 'r2c2');
      addTearDown(() {
        for (final n in [
          col0Row0,
          col1Row0,
          col2Row0,
          bannerRow1,
          col0Row2,
          col1Row2,
          col2Row2,
        ]) {
          n.dispose();
        }
      });

      final rects = <FocusNode, Rect>{
        col0Row0: const Rect.fromLTWH(0, 0, 200, 120),
        col1Row0: const Rect.fromLTWH(220, 0, 200, 120),
        col2Row0: const Rect.fromLTWH(440, 0, 200, 120),
        bannerRow1: const Rect.fromLTWH(0, 140, 640, 80),
        col0Row2: const Rect.fromLTWH(0, 240, 200, 120),
        col1Row2: const Rect.fromLTWH(220, 240, 200, 120),
        col2Row2: const Rect.fromLTWH(440, 240, 200, 120),
      };

      // 从第 3 列（中心 x = 540）向下进入全宽横幅，再继续向下应保持在第 3 列
      const anchorX = 540.0;
      final step1 = TvFocusUtils.pickInDirection(
        originRect: rects[col2Row0]!,
        candidates: [bannerRow1, col0Row2, col1Row2, col2Row2],
        direction: TraversalDirection.down,
        anchorCoord: anchorX,
        rectResolver: (n) => rects[n],
      );
      expect(step1, same(bannerRow1));

      final step2 = TvFocusUtils.pickInDirection(
        originRect: rects[bannerRow1]!,
        candidates: [col0Row2, col1Row2, col2Row2],
        direction: TraversalDirection.down,
        anchorCoord: anchorX,
        rectResolver: (n) => rects[n],
      );
      expect(step2, same(col2Row2));
    });

    test('瀑布流不等高卡片向下移动不斜跳到邻列', () {
      final leftTall = FocusNode(debugLabel: 'leftTall');
      final leftNext = FocusNode(debugLabel: 'leftNext');
      final rightMid = FocusNode(debugLabel: 'rightMid');
      addTearDown(() {
        leftTall.dispose();
        leftNext.dispose();
        rightMid.dispose();
      });

      final rects = <FocusNode, Rect>{
        leftTall: const Rect.fromLTWH(0, 0, 200, 220),
        rightMid: const Rect.fromLTWH(220, 150, 200, 120),
        leftNext: const Rect.fromLTWH(0, 240, 200, 140),
      };

      final next = TvFocusUtils.pickInDirection(
        originRect: rects[leftTall]!,
        candidates: [rightMid, leftNext],
        direction: TraversalDirection.down,
        anchorCoord: rects[leftTall]!.center.dx,
        rectResolver: (n) => rects[n],
      );
      expect(next, same(leftNext));
    });

    test('尾行卡片数量不足时平滑落到最近邻列', () {
      final r0c2 = FocusNode(debugLabel: 'r0c2');
      final r1c0 = FocusNode(debugLabel: 'r1c0');
      final r1c1 = FocusNode(debugLabel: 'r1c1');
      addTearDown(() {
        r0c2.dispose();
        r1c0.dispose();
        r1c1.dispose();
      });

      final rects = <FocusNode, Rect>{
        r0c2: const Rect.fromLTWH(440, 0, 200, 120),
        r1c0: const Rect.fromLTWH(0, 140, 200, 120),
        r1c1: const Rect.fromLTWH(220, 140, 200, 120),
      };

      final next = TvFocusUtils.pickInDirection(
        originRect: rects[r0c2]!,
        candidates: [r1c0, r1c1],
        direction: TraversalDirection.down,
        anchorCoord: rects[r0c2]!.center.dx,
        rectResolver: (n) => rects[n],
      );
      expect(next, same(r1c1));
    });
  });

  group('TvShell + TvFocusRegion 集成行为', () {
    testWidgets('分区跳转、当前激活项定位、区域焦点记忆与边界锁均线性生效', (tester) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var selectedNav = 1;
      var selectedTab = 1;
      var tapCount = 0;
      var backCount = 0;

      final sideNodes = List.generate(4, (i) => FocusNode(debugLabel: 's$i'));
      final tabNodes = List.generate(3, (i) => FocusNode(debugLabel: 't$i'));
      final cardNodes = List.generate(6, (i) => FocusNode(debugLabel: 'c$i'));
      addTearDown(() {
        for (final n in [...sideNodes, ...tabNodes, ...cardNodes]) {
          n.dispose();
        }
      });

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) =>
              TvShell(onBack: () => backCount++, child: child!),
          home: Scaffold(
            body: Row(
              children: [
                TvFocusRegion(
                  id: TvRegionId.mainSidebar,
                  entryMode: TvRegionEntryMode.activeOrRemember,
                  entryResolver: TvFocusRegion.tailVerticalIndex(
                    indexGetter: () => selectedNav,
                    countGetter: () => 2,
                  ),
                  rightRegionIds: const [TvRegionId.mainBody],
                  trapLeft: true,
                  trapUp: true,
                  trapDown: true,
                  child: SizedBox(
                    width: 120,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        for (var i = 0; i < sideNodes.length; i++)
                          SizedBox(
                            width: 100,
                            height: 44,
                            child: TvFocusable(
                              focusNode: sideNodes[i],
                              onTap: () => tapCount++,
                              child: Text('Side $i'),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: TvFocusRegion(
                    id: TvRegionId.mainBody,
                    isPrimary: true,
                    leftRegionIds: const [TvRegionId.mainSidebar],
                    trapDown: true,
                    trapRight: true,
                    child: Column(
                      children: [
                        TvFocusRegion(
                          id: TvRegionId.homeTabs,
                          entryMode: TvRegionEntryMode.activeOrRemember,
                          entryResolver: TvFocusRegion.horizontalIndex(
                            () => selectedTab,
                          ),
                          leftRegionIds: const [TvRegionId.mainSidebar],
                          downRegionIds: const [TvRegionId.homeContent],
                          trapUp: true,
                          trapRight: true,
                          child: SizedBox(
                            height: 48,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                for (var i = 0; i < tabNodes.length; i++)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                    child: SizedBox(
                                      width: 80,
                                      height: 36,
                                      child: TvFocusable(
                                        focusNode: tabNodes[i],
                                        onTap: () => tapCount++,
                                        child: Text('Tab $i'),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        Expanded(
                          child: TvFocusRegion(
                            id: TvRegionId.homeContent,
                            isPrimary: true,
                            upRegionIds: const [TvRegionId.homeTabs],
                            leftRegionIds: const [TvRegionId.mainSidebar],
                            trapDown: true,
                            trapRight: true,
                            child: GridView.builder(
                              gridDelegate:
                                  const SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: 3,
                                    mainAxisSpacing: 12,
                                    crossAxisSpacing: 12,
                                    childAspectRatio: 1.8,
                                  ),
                              itemCount: cardNodes.length,
                              itemBuilder: (context, index) => TvFocusable(
                                focusNode: cardNodes[index],
                                onTap: () => tapCount++,
                                child: Text('Card $index'),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      // 首帧自动落焦到主区域第一张卡片（无需等待 350ms 定时器）
      await tester.pump();
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(cardNodes[0]));

      // 向右移动到 c1，再向下到 c4
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(cardNodes[1]));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(cardNodes[4]));

      // 在底行继续按 ↓：被 trapDown 锁在原卡片，不会斜飞到左侧边栏底部
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(cardNodes[4]));

      // 按 ← 到 c3，再按 ← 跨区进入侧边栏当前激活项（尾部 2 项中 index=1 即 sideNodes[3]）
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(cardNodes[3]));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(sideNodes[3]));

      // 从侧边栏按 → 回到内容区，恢复上次离开的 c3
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(cardNodes[3]));

      // 回到首行 c0 后按 ↑ 进入 homeTabs，落到当前激活 Tab（selectedTab = 1）
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(cardNodes[0]));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(tabNodes[1]));

      // 从 Tab 按 ↓ 回到内容区记忆节点 c0
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(cardNodes[0]));

      // 普通无长按控件：OK 按下即刻触发，无需等待松手
      await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(tapCount, 1);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(tapCount, 1);

      // 未被子控件消费的 ESC 走 onBack 兜底
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(backCount, 1);
    });

    testWidgets('长网格滚到视口边缘自动预滚加载并保持同列，不会跳出列表', (tester) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      final sideNode = FocusNode(debugLabel: 'side');
      addTearDown(sideNode.dispose);
      final nodes = <int, FocusNode>{};
      addTearDown(() {
        for (final n in nodes.values) {
          n.dispose();
        }
      });

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => TvShell(child: child!),
          home: Scaffold(
            body: Row(
              children: [
                TvFocusRegion(
                  id: TvRegionId.mainSidebar,
                  rightRegionIds: const [TvRegionId.mainBody],
                  trapLeft: true,
                  child: SizedBox(
                    width: 100,
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: SizedBox(
                        width: 80,
                        height: 44,
                        child: TvFocusable(
                          focusNode: sideNode,
                          onTap: () {},
                          child: const Text('Side'),
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: TvFocusRegion(
                    id: TvRegionId.mainBody,
                    isPrimary: true,
                    leftRegionIds: const [TvRegionId.mainSidebar],
                    trapDown: true,
                    trapRight: true,
                    child: GridView.builder(
                      controller: scrollController,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            mainAxisSpacing: 12,
                            crossAxisSpacing: 12,
                            mainAxisExtent: 180,
                          ),
                      itemCount: 60,
                      itemBuilder: (context, index) {
                        final node = nodes.putIfAbsent(
                          index,
                          () => FocusNode(debugLabel: 'item_$index'),
                        );
                        return TvFocusable(
                          focusNode: node,
                          onTap: () {},
                          child: Text('Item $index'),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      await tester.pump();
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(nodes[0]));

      // 先切到第 2 列（index = 1）
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(nodes[1]));

      // 连续向下移动 8 次，跨越多屏与懒加载缓存区边界
      for (var step = 0; step < 8; step++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
      }

      // 焦点始终留在网格第 2 列（index % 3 == 1），且滚动位置明显前进，未飞到侧边栏
      final current = FocusManager.instance.primaryFocus;
      expect(current, isNot(same(sideNode)));
      expect(scrollController.offset, greaterThan(400));
      final focusedIndex = nodes.entries
          .firstWhere((e) => identical(e.value, current))
          .key;
      expect(focusedIndex % 3, 1);
      expect(focusedIndex, greaterThanOrEqualTo(19));
    });

    testWidgets('带长按回调的卡片在松手时触发短按、按住超过 500ms 触发长按', (tester) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var taps = 0;
      var longPresses = 0;
      final cardNode = FocusNode(debugLabel: 'card');
      addTearDown(cardNode.dispose);

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => TvShell(child: child!),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 240,
                height: 140,
                child: InkWell(
                  focusNode: cardNode,
                  onTap: () => taps++,
                  onLongPress: () => longPresses++,
                  child: const Text('Video Card'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.pump();
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(cardNode));

      // 短按：按下时不立即触发，松手触发短按
      await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
      await tester.pump(const Duration(milliseconds: 100));
      expect(taps, 0);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(taps, 1);
      expect(longPresses, 0);

      // 长按：按住超过 500ms 触发长按，松手不再补发短按
      await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
      await tester.pump(const Duration(milliseconds: 550));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(longPresses, 1);
      expect(taps, 1);
    });
  });

  group('列表/网格结构导航与固定焦点线滚动', () {
    testWidgets('越过中线后每按一次 ↓ 内容恰好滚动一行，焦点项停在视口中线', (tester) async {
      final nodes = _Nodes();
      addTearDown(nodes.dispose);
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await _pumpTvApp(
        tester,
        GridView.builder(
          controller: controller,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            mainAxisExtent: 180,
          ),
          itemCount: 60,
          itemBuilder: (context, index) => TvFocusable(
            focusNode: nodes[index],
            onTap: () {},
            child: Text('Item $index'),
          ),
        ),
      );
      expect(_focused, same(nodes[0]));

      final offsets = <double>[];
      for (var row = 1; row <= 6; row++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(_focused, same(nodes[row * 3]));
        offsets.add(controller.offset);
      }
      // 行距 192、视口高 540：第 r 行中心对齐中线时偏移 = 192r + 90 - 270；首行受 0 夹紧
      expect(offsets, [for (var r = 1; r <= 6; r++) 192.0 * r - 180]);
      expect(tester.getRect(find.text('Item 18')).center.dy, closeTo(270, 0.5));
    });

    testWidgets('列表按索引逐项移动：左右交错排布、分隔线都不会跳项', (tester) async {
      final nodes = _Nodes();
      addTearDown(nodes.dispose);

      await _pumpTvApp(
        tester,
        ListView.separated(
          itemCount: 6,
          separatorBuilder: (_, _) => const SizedBox(height: 12),
          itemBuilder: (context, index) => Align(
            alignment: index.isEven
                ? Alignment.centerLeft
                : Alignment.centerRight,
            child: SizedBox(
              width: 200,
              height: 80,
              child: TvFocusable(
                focusNode: nodes[index],
                onTap: () {},
                child: Text('Row $index'),
              ),
            ),
          ),
        ),
      );
      expect(_focused, same(nodes[0]));

      // 纯几何算法会优先选同列的第 2 项而跳过右侧的第 1 项
      for (var i = 1; i <= 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(_focused, same(nodes[i]));
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(_focused, same(nodes[2]));
    });

    testWidgets('网格尾行不足时落到最近列，返回时回到原列', (tester) async {
      final nodes = _Nodes();
      addTearDown(nodes.dispose);

      await _pumpTvApp(
        tester,
        GridView.count(
          crossAxisCount: 3,
          childAspectRatio: 3,
          children: [
            for (var i = 0; i < 7; i++)
              TvFocusable(
                focusNode: nodes[i],
                onTap: () {},
                child: Text('Cell $i'),
              ),
          ],
        ),
      );
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      await press(LogicalKeyboardKey.arrowRight);
      await press(LogicalKeyboardKey.arrowRight);
      expect(_focused, same(nodes[2]));
      await press(LogicalKeyboardKey.arrowDown);
      expect(_focused, same(nodes[5]));
      await press(LogicalKeyboardKey.arrowDown);
      expect(_focused, same(nodes[6]));
      await press(LogicalKeyboardKey.arrowUp);
      expect(_focused, same(nodes[5]));
      // 行内到头不换行
      await press(LogicalKeyboardKey.arrowRight);
      expect(_focused, same(nodes[5]));
    });

    testWidgets('快速连按：目标项未构建时先滚动，期间的按键排队执行不丢失', (tester) async {
      final nodes = _Nodes();
      addTearDown(nodes.dispose);
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await _pumpTvApp(
        tester,
        ListView.builder(
          controller: controller,
          itemExtent: 150,
          scrollCacheExtent: const ScrollCacheExtent.pixels(0),
          itemCount: 30,
          itemBuilder: (context, index) => TvFocusable(
            focusNode: nodes[index],
            onTap: () {},
            child: Text('Line $index'),
          ),
        ),
      );
      expect(_focused, same(nodes[0]));

      // 按键之间不推进时间，模拟按住方向键时滚动跟不上的情况
      for (var i = 0; i < 6; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(_focused, same(nodes[6]));
      expect(controller.offset, 6 * 150.0 + 75 - 270);
    });

    testWidgets('纵向列表中的横向卡片行：左右按索引移动，上下换行保持视觉列', (tester) async {
      final nodes = _Nodes();
      addTearDown(nodes.dispose);
      final rowControllers = List.generate(3, (_) => ScrollController());
      addTearDown(() {
        for (final c in rowControllers) {
          c.dispose();
        }
      });

      await _pumpTvApp(
        tester,
        ListView.builder(
          itemCount: 3,
          itemBuilder: (context, row) => SizedBox(
            height: 140,
            child: ListView.builder(
              controller: rowControllers[row],
              scrollDirection: Axis.horizontal,
              itemExtent: 180,
              itemCount: 12,
              itemBuilder: (context, col) => Padding(
                padding: const EdgeInsets.all(8),
                child: TvFocusable(
                  focusNode: nodes[(row, col)],
                  onTap: () {},
                  child: Text('Card $row-$col'),
                ),
              ),
            ),
          ),
        ),
      );
      expect(_focused, same(nodes[(0, 0)]));

      for (var i = 0; i < 4; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
      }
      expect(_focused, same(nodes[(0, 4)]));
      // 第 5 张卡片中心（810）对齐视口中线（480）
      expect(rowControllers[0].offset, 330);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(_focused, same(nodes[(1, 2)]));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(_focused, same(nodes[(0, 4)]));
    });

    testWidgets('瀑布流按列移动，不因卡片不等高串到邻列', (tester) async {
      final nodes = _Nodes();
      addTearDown(nodes.dispose);
      // 按“放入最短列”排布后：左列 0、2、4、7，右列 1、3、5、6
      const heights = [100.0, 220.0, 160.0, 90.0, 200.0, 120.0, 150.0, 80.0];

      await _pumpTvApp(
        tester,
        MasonryGridView.count(
          crossAxisCount: 2,
          itemCount: heights.length,
          itemBuilder: (context, index) => SizedBox(
            height: heights[index],
            child: TvFocusable(
              focusNode: nodes[index],
              onTap: () {},
              child: Text('Tile $index'),
            ),
          ),
        ),
      );
      expect(_focused, same(nodes[0]));

      Future<void> expectPath(LogicalKeyboardKey key, List<int> path) async {
        for (final index in path) {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
          expect(_focused, same(nodes[index]));
        }
      }

      await expectPath(LogicalKeyboardKey.arrowDown, [2, 4, 7]);
      await expectPath(LogicalKeyboardKey.arrowRight, [6]);
      await expectPath(LogicalKeyboardKey.arrowUp, [5, 3, 1]);
    });

    testWidgets('列表头部按钮与网格之间上下移动', (tester) async {
      final nodes = _Nodes();
      addTearDown(nodes.dispose);

      await _pumpTvApp(
        tester,
        CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Row(
                children: [
                  for (final name in ['sort', 'filter'])
                    SizedBox(
                      width: 120,
                      height: 48,
                      child: TvFocusable(
                        focusNode: nodes[name],
                        onTap: () {},
                        child: Text(name),
                      ),
                    ),
                ],
              ),
            ),
            SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 4,
                childAspectRatio: 2,
              ),
              itemCount: 8,
              itemBuilder: (context, index) => TvFocusable(
                focusNode: nodes[index],
                onTap: () {},
                child: Text('Grid $index'),
              ),
            ),
          ],
        ),
      );
      expect(_focused, same(nodes['sort']));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(_focused, same(nodes[0]));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(_focused, same(nodes[1]));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(_focused, same(nodes['filter']));
    });
  });
}

FocusNode? get _focused => FocusManager.instance.primaryFocus;

Future<void> _pumpTvApp(WidgetTester tester, Widget body) async {
  tester.view.physicalSize = const Size(960, 540);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => TvShell(child: child!),
      home: Scaffold(body: body),
    ),
  );
  await tester.pump();
  await tester.pump();
}

/// 按 key 懒创建焦点节点，测试结束统一释放。
class _Nodes {
  final _nodes = <Object, FocusNode>{};

  FocusNode operator [](Object key) =>
      _nodes.putIfAbsent(key, () => FocusNode(debugLabel: '$key'));

  void dispose() {
    for (final node in _nodes.values) {
      node.dispose();
    }
  }
}
