import 'dart:io' show Platform;

import 'package:PiliPlus/utils/android/bindings.g.dart';

abstract final class PlatformUtils {
  /// 电视模式：`--dart-define=PILI_TV=true` 强制开启，否则由原生侧识别电视设备
  static final bool isTV =
      Platform.isAndroid &&
      (const bool.fromEnvironment('PILI_TV') || AndroidHelper.isTv);

  @pragma("vm:platform-const")
  static final bool isMobile = Platform.isAndroid || Platform.isIOS;

  @pragma("vm:platform-const")
  static final bool isDesktop =
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  @pragma("vm:platform-const")
  static final bool isDarwin = Platform.isIOS || Platform.isMacOS;
}
