import 'dart:io' show Platform, exit;

import 'package:PiliPlus/utils/android/bindings.g.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding, Size;
import 'package:nativeapi/nativeapi.dart' as nativeapi show Size;
import 'package:win32/win32.dart' as kernel32;

abstract final class DeviceUtils {
  static final int sdkInt = AndroidHelper.sdkInt();

  static final isChromeOS = Platform.isAndroid && AndroidHelper.isChromeOS;

  static bool get isTablet {
    return size.shortestSide >= 600;
  }

  static Size get size {
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    return view.physicalSize / view.devicePixelRatio;
  }

  /// 电视默认界面缩放：不同 ROM 的屏幕密度差异很大，统一折算到 960x540dp
  /// 的电视设计画布（与 1080p@xhdpi 一致），保证远距离观看的元素尺寸。
  /// 每个进程只计算一次，保证 binding 与 MediaQuery 使用同一个缩放值。
  static final double tvUiScale = () {
    final scale = size.shortestSide / 540;
    if (!scale.isFinite || scale <= 1.0) return 1.0;
    return (scale.clamp(1.0, 2.0) * 100).roundToDouble() / 100;
  }();

  static String get platformName => PlatformUtils.isDesktop
      ? 'desktop'
      : isTablet
      ? 'pad'
      : 'phone';

  static void exitApp() {
    if (Platform.isWindows) {
      // flutter_inappwebview
      // 6.2.0-beta.2+ https://github.com/pichillilorenzo/flutter_inappwebview/issues/2482
      // 6.1.5 https://github.com/pichillilorenzo/flutter_inappwebview/issues/2512#issuecomment-3031039587
      final hProcess = kernel32.GetCurrentProcess();
      kernel32.TerminateProcess(hProcess, 0);
    } else {
      exit(0);
    }
  }

  // Linux 的 workArea 不含顶栏、窗口间隙与标题栏，固定 400×720 的最小
  // 尺寸会把窗口顶出屏幕（Wayland 平铺合成器尤其明显）。其余平台维持原行为。
  static nativeapi.Size get desktopMinSize => Platform.isLinux
      ? const nativeapi.Size(width: 0, height: 0)
      : const nativeapi.Size(width: 400, height: 720);
}
