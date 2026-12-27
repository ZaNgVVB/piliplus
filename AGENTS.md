# AGENTS.md

## 电视版（Android TV）

- 电视相关代码集中在 `lib/tv/`，对上游文件只做少量接入，便于与上游同步。
- `PlatformUtils.isTV`：`--dart-define=PILI_TV=true` 强制开启；否则由原生
  `AndroidHelper.isTv` 判断（leanback 特性 / 电视 UI 模式 / 无触摸屏）。
- 纯手势点击区要让遥控器能选中：把调用处的 `GestureDetector(` 换成
  `TvGestureDetector(`（`lib/tv/tv_focusable.dart`），不要额外包一层改缩进。
- 方向键导航（`tv_traversal_policy.dart`）按顺序查找：列表/网格内按索引移动
  （`tv_sliver_navigator.dart`，任意 SliverList/SliverGrid/MasonryGrid 自动生效，
  页面无需接入）→ 同一滚动视口内几何选取 → `TvFocusRegion` 区域内/邻接/锁边 →
  全局几何兜底。只有需要跨区跳转或锁边时才给页面加 `TvFocusRegion`。
- 落焦后的滚动统一走 `TvFocusScroll.reveal`（`tv_focus_scroll.dart`）：列表项
  居中对齐（固定焦点线），其他控件只做留边距的最小滚动；不要另写 ensureVisible。
- 电视焦点单测：WSL 下运行 `bash ~/tv-build/scripts/tv_test.sh`。项目内直接
  `flutter test` 会因 `cnativeapi` 的 native assets hook 需要 pkg-config/gtk 而失败，
  脚本改用软链接 `lib/tv`、`test/tv` 的隔离包；`tv_player_focus.dart` 依赖播放器，
  需用 `~/tv-build/scripts/analyze.sh` 在完整项目副本中检查。
- 构建电视版 APK（ARM 通用包，`tv=1` 会去掉插件自带的 x86_64 库）：

  ```sh
  flutter build apk --release --target-platform android-arm,android-arm64 \
    --dart-define=PILI_TV=true --android-project-arg tv=1 \
    --dart-define-from-file=pili_release.json
  ```

## 本地构建注意

- 构建前需按 `lib/scripts/patch.ps1 android` 的步骤给 Flutter SDK 以及
  pub 缓存里的 `material_ui` 打补丁（与 CI 一致），否则编译不过。
- `compileSdk = 37`（AGP 9.1）要求 SDK 中有 `platforms/android-37`；
  sdkmanager 只提供 `platforms;android-37.0`，可复制一份为 `android-37`，
  并把其中 `package.xml`、`source.properties` 的 API 级别改为 `37`。

## 检查

- `dart analyze <改动文件>`；项目代码均为 `dart format` 格式，提交前格式化改动文件。
