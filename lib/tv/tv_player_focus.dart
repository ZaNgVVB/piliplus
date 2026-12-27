import 'dart:async';

import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/tv/tv_focus_region.dart';
import 'package:PiliPlus/tv/tv_focus_utils.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 共享的遥控器左右快进/快退处理：
/// 短按单步跳转；按住超过 200ms 进入连续拖动并在 2 秒后提速，松开时一次性跳转。
void _handleTvSeekKey(
  PlPlayerController ctr,
  KeyEvent event, {
  required bool forward,
  VoidCallback? onLiveKeyDown,
  bool keepControlsVisible = false,
}) {
  if (ctr.videoPlayerController == null) {
    return;
  }
  if (ctr.isLive) {
    if (event is KeyDownEvent) {
      onLiveKeyDown?.call();
    }
    return;
  }
  if (keepControlsVisible && event is KeyDownEvent) {
    ctr.controls = true;
  }
  if (event is KeyDownEvent) {
    ctr
      ..cancelLongPressTimer()
      ..seekPosition.value = ctr.position.value;
    var ticks = 0;
    ctr.longPressTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      ticks++;
      if (keepControlsVisible) {
        ctr.controls = true;
      }
      // 按住 2 秒后加速
      final step = ctr.fastForBackwardInSeconds * (ticks > 10 ? 3 : 1);
      final next = ctr.seekPosition.value + (forward ? step : -step);
      final clamped = next.clamp(0, ctr.duration.value).toInt();
      ctr
        ..isSeeking.value = true
        ..seekPosition.value = clamped;
      if (!ctr.isFileSource && ctr.showSeekPreview) {
        ctr.updatePreviewIndex(clamped);
      }
    });
  } else if (event is KeyUpEvent) {
    ctr.cancelLongPressTimer();
    if (ctr.isSeeking.value) {
      ctr
        ..isSeeking.value = false
        ..onForwardBackward(Duration(seconds: ctr.seekPosition.value));
    } else if (forward) {
      ctr.onForward(ctr.fastForBackwardDuration);
    } else {
      ctr.onBackward(ctr.fastForBackwardDuration);
    }
  }
}

/// 电视端播放器进度条可聚焦容器（嵌在 [BottomControl] 内）：
/// - 控制栏显示时成为独立的中间行（顶栏 ↔ 进度条 ↔ 底栏按钮）；
/// - 聚焦后按左右精细快进/快退（支持长按加速），按 OK 暂停/继续，按上下切回顶栏/底栏。
class TvPlayerProgressFocus extends StatelessWidget {
  const TvPlayerProgressFocus({
    super.key,
    required this.controller,
    required this.child,
  });

  final PlPlayerController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!PlatformUtils.isTV || controller.isLive) {
      return child;
    }
    return TvFocusRegion(
      id: TvRegionId.playerProgress,
      rememberFocus: false,
      upRegionIds: const <String>[TvRegionId.playerTopBar],
      downRegionIds: const <String>[TvRegionId.playerBottomBar],
      trapLeft: true,
      trapRight: true,
      child: Focus(
        debugLabel: 'TvPlayerProgressBar',
        onFocusChange: (hasFocus) {
          if (!hasFocus) {
            controller.cancelLongPressTimer();
          }
        },
        onKeyEvent: (node, event) {
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.arrowLeft ||
              key == LogicalKeyboardKey.arrowRight) {
            _handleTvSeekKey(
              controller,
              event,
              forward: key == LogicalKeyboardKey.arrowRight,
              keepControlsVisible: true,
            );
            return KeyEventResult.handled;
          }
          if (TvFocusUtils.isOkKey(key)) {
            if (event is KeyDownEvent &&
                controller.videoPlayerController != null) {
              controller
                ..controls = true
                ..onDoubleTapCenter();
            }
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: child,
      ),
    );
  }
}

/// 电视遥控器操控播放器（放在播放器内部，包住画面和控制栏）。
///
/// - 小窗：画面本身可被选中，OK 进入全屏，方向键交给普通焦点导航；
/// - 全屏、控制栏隐藏：OK 暂停/继续（暂停时呼出控制栏），左右快退/快进
///   （按住连续拖动），上下呼出控制栏，菜单键打开设置面板；
/// - 全屏、控制栏显示：方向键在顶栏/进度条/底栏三行间线性移动，返回/ESC 键先收起控制栏。
class TvPlayerFocus extends StatefulWidget {
  const TvPlayerFocus({
    super.key,
    required this.controller,
    required this.controlsNode,
    required this.child,
    this.onMenu,
  });

  final PlPlayerController controller;

  /// 控制栏所在的焦点域，控制栏显示时焦点只在其中移动
  final FocusScopeNode controlsNode;

  final Widget child;

  /// 菜单键：打开设置面板，为空时改为呼出控制栏
  final VoidCallback? onMenu;

  @override
  State<TvPlayerFocus> createState() => _TvPlayerFocusState();
}

class _TvPlayerFocusState extends State<TvPlayerFocus> {
  final FocusNode _surfaceNode = FocusNode(debugLabel: 'TvPlayerSurface');
  late final StreamSubscription<bool> _controlsSub;
  late final StreamSubscription<bool> _fullScreenSub;

  /// 返回键按下时收起了控制栏，对应的抬起事件也要吞掉，避免触发系统返回
  bool _consumeBackUp = false;

  PlPlayerController get _ctr => widget.controller;

  @override
  void initState() {
    super.initState();
    _controlsSub = _ctr.showControls.listen((visible) {
      // 控制栏（及其附属按钮）隐藏后，焦点若还停在播放器内的某个按钮上，收回到画面
      if (!visible && _surfaceNode.hasFocus && !_surfaceNode.hasPrimaryFocus) {
        _surfaceNode.requestFocus();
      }
    });
    _fullScreenSub = _ctr.isFullScreen.listen((_) => _focusSurfaceLater());
    // 自动全屏发生在播放器创建之前，挂载时已处于全屏则主动接管焦点
    if (_ctr.isFullScreen.value) {
      _focusSurfaceLater();
    }
  }

  void _focusSurfaceLater() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _surfaceNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _controlsSub.cancel();
    _fullScreenSub.cancel();
    _surfaceNode.dispose();
    super.dispose();
  }

  bool get _hasPlayer => _ctr.videoPlayerController != null;

  void _onActivate() {
    if (!_ctr.isFullScreen.value) {
      _ctr.triggerFullScreen(status: true);
      return;
    }
    if (!_hasPlayer) return;
    final wasPlaying = _ctr.videoPlayerController!.state.playing;
    _ctr.onDoubleTapCenter();
    if (wasPlaying) {
      _showControls();
    }
  }

  void _showControls() {
    _ctr.controls = true;
    // 等控制栏取消 ExcludeFocus 后，优先落在底部控制栏（记忆或首项播放/暂停按钮）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_ctr.showControls.value) return;
      if (TvFocusRegion.focusInScope(
        widget.controlsNode,
        TvRegionId.playerBottomBar,
      )) {
        return;
      }
      // 兜底（如直播间自定义控制栏未划分区域时）：取最左下角可见控件
      FocusNode? target;
      Rect? targetRect;
      for (final node in widget.controlsNode.traversalDescendants) {
        if (node is FocusScopeNode) continue;
        final rect = TvFocusUtils.rectOf(node);
        if (rect == null || rect.isEmpty) continue;
        if (target == null ||
            rect.bottom > targetRect!.bottom + 8 ||
            ((rect.bottom - targetRect.bottom).abs() <= 8 &&
                rect.left < targetRect.left)) {
          target = node;
          targetRect = rect;
        }
      }
      target?.requestFocus();
    });
  }

  void _hideControls() {
    _ctr.controls = false;
    _surfaceNode.requestFocus();
  }

  void _onMenu() => (widget.onMenu ?? _showControls)();

  bool _onMediaKey(KeyEvent event) {
    final key = event.logicalKey;
    final isMediaKey =
        key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause ||
        key == LogicalKeyboardKey.mediaFastForward ||
        key == LogicalKeyboardKey.mediaRewind;
    if (!isMediaKey) return false;
    if (event is! KeyDownEvent || !_hasPlayer) return true;
    final playing = _ctr.videoPlayerController!.state.playing;
    if (key == LogicalKeyboardKey.mediaPlayPause ||
        (key == LogicalKeyboardKey.mediaPlay && !playing) ||
        (key == LogicalKeyboardKey.mediaPause && playing)) {
      _ctr.onDoubleTapCenter();
    } else if (!_ctr.isLive) {
      if (key == LogicalKeyboardKey.mediaFastForward) {
        _ctr.onForward(_ctr.fastForBackwardDuration);
      } else if (key == LogicalKeyboardKey.mediaRewind) {
        _ctr.onBackward(_ctr.fastForBackwardDuration);
      }
    }
    return true;
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (_onMediaKey(event)) {
      return KeyEventResult.handled;
    }
    if (!_ctr.isFullScreen.value) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    final isDown = event is KeyDownEvent;
    final isBack = TvFocusUtils.isBackKey(key);

    if (widget.controlsNode.hasFocus) {
      if (isBack) {
        if (isDown) {
          _consumeBackUp = true;
          _hideControls();
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.contextMenu) {
        if (isDown) _onMenu();
        return KeyEventResult.handled;
      }
      // 操作控制栏时重置自动隐藏计时
      if (isDown) _ctr.controls = true;
      return KeyEventResult.ignored;
    }

    if (isBack) {
      if (_consumeBackUp) {
        if (event is KeyUpEvent) _consumeBackUp = false;
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      if (isDown) _showControls();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      _handleTvSeekKey(
        _ctr,
        event,
        forward: key == LogicalKeyboardKey.arrowRight,
        onLiveKeyDown: _showControls,
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.contextMenu) {
      if (isDown) _onMenu();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: _SurfaceActivateAction(this),
      },
      child: Focus(
        focusNode: _surfaceNode,
        autofocus: true,
        onKeyEvent: _onKeyEvent,
        child: widget.child,
      ),
    );
  }
}

/// 仅当播放器画面自身为主焦点时才响应 [ActivateIntent]，
/// 避免控制栏或子控件缺少激活动作时冒泡误触发暂停/播放。
class _SurfaceActivateAction extends Action<ActivateIntent> {
  _SurfaceActivateAction(this._state);

  final _TvPlayerFocusState _state;

  @override
  bool isEnabled(ActivateIntent intent) => _state._surfaceNode.hasPrimaryFocus;

  @override
  Object? invoke(ActivateIntent intent) {
    _state._onActivate();
    return null;
  }
}
