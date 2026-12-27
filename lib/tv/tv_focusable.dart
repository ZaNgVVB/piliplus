import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:flutter/widgets.dart';

/// 让纯手势（[GestureDetector]）的点击区域在电视上能被遥控器选中，并用 OK 键触发。
///
/// 非电视设备直接返回 [child]，不改变原有交互；焦点框由全局的 `TvFocusHighlight`
/// 统一绘制，这里只负责“可聚焦 + 可激活”。
class TvFocusable extends StatelessWidget {
  const TvFocusable({
    super.key,
    required this.onTap,
    required this.child,
    this.focusNode,
    this.autofocus = false,
  });

  @visibleForTesting
  static bool? debugForceEnabled;

  final VoidCallback? onTap;
  final Widget child;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final onTap = this.onTap;
    if (!(debugForceEnabled ?? PlatformUtils.isTV) || onTap == null) {
      return child;
    }
    return FocusableActionDetector(
      focusNode: focusNode,
      autofocus: autofocus,
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            onTap();
            return null;
          },
        ),
      },
      child: child,
    );
  }
}

/// [GestureDetector] 的直接替代：参数与常用的 GestureDetector 一致，
/// 电视上额外支持遥控器选中并用 OK 键触发 [onTap]。
///
/// 只需把调用处的 `GestureDetector(` 换成 `TvGestureDetector(`，
/// 改动面最小，便于与上游同步。
class TvGestureDetector extends StatelessWidget {
  const TvGestureDetector({
    super.key,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTap,
    this.behavior,
    required this.child,
  });

  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;
  final HitTestBehavior? behavior;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      onTap: onTap,
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTap: onSecondaryTap,
        behavior: behavior,
        child: child,
      ),
    );
  }
}
