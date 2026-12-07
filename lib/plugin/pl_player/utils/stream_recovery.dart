/// 播放流恢复决策结果：区分正常播完、触发链接刷新恢复以及忽略重复事件。
enum CompletedAction {
  /// 正常播完（或超出重试上限后放行）。
  complete,

  /// 判定为异常提前 EOF，应刷新链接并从当前位置续播。
  recover,

  /// 已有恢复流程在进行中，忽略旧流产生的尾部 EOF。
  ignore,
}

/// 点播网络流的过期检测、提前 EOF 判定与恢复状态机。
///
/// 解决长时间退后台后 TCP 断流或 B 站签名直链（`deadline` / `hdnts` `exp`）过期，
/// 导致 mpv 触发 `eof-reached` 被误判为播完并自动跳到下一集的问题。
class StreamRecovery {
  StreamRecovery({
    DateTime Function()? now,
    this.prematureEofThreshold = const Duration(seconds: 3),
    this.expirySafetyMargin = const Duration(minutes: 2),
    this.fallbackBackgroundRefreshThreshold = const Duration(minutes: 45),
    this.maxPrematureEofRetries = 2,
    this.progressResetDistance = const Duration(seconds: 3),
  }) : _now = now ?? _defaultNow;

  static DateTime _defaultNow() => DateTime.now().toUtc();

  final DateTime Function() _now;

  /// 距离视频总时长超过该阈值就收到 `eof-reached`，视为异常提前 EOF。
  final Duration prematureEofThreshold;

  /// 距离签名链接过期时间不足该余量时，回前台即主动刷新链接。
  final Duration expirySafetyMargin;

  /// 若链接中无法解析出过期时间，退后台超过该时长后回前台主动刷新链接。
  final Duration fallbackBackgroundRefreshThreshold;

  /// 播放进度未有效推进前，允许连续触发提前 EOF 恢复的最大次数。
  final int maxPrematureEofRetries;

  /// 恢复后播放进度超过上次失败位置该距离，视为恢复成功并清零重试计数。
  final Duration progressResetDistance;

  bool _isVodNetwork = false;
  DateTime? _urlExpiry;
  DateTime? _loadedAt;
  DateTime? _backgroundedAt;
  bool _recoveryInProgress = false;
  bool _countedPrematureEofRetry = false;
  int _consecutivePrematureEofRetries = 0;
  int? _lastPrematureEofPositionMs;

  bool get isRecoveryInProgress => _recoveryInProgress;
  DateTime? get urlExpiry => _urlExpiry;

  /// 记录当前加载的媒体源信息。
  ///
  /// [isRecovery] 为 `true` 时表示同一视频的恢复刷新，保留连续重试计数以防止
  /// 服务端实际截断文件导致死循环。
  void onSourceLoaded({
    required Iterable<String?> urls,
    required bool isVodNetwork,
    bool isRecovery = false,
  }) {
    final loadedAt = _now().toUtc();
    _isVodNetwork = isVodNetwork;
    _loadedAt = isVodNetwork ? loadedAt : null;
    final parsedExpiry = isVodNetwork ? earliestExpiry(urls) : null;
    // 若刚获取的新链接在本地时钟下已过期，说明设备系统时钟可能存在偏移，
    // 放弃基于绝对时间戳的判定，改走后台时长兜底与提前 EOF 被动恢复，避免死循环。
    _urlExpiry =
        parsedExpiry != null &&
            parsedExpiry.isAfter(loadedAt.add(expirySafetyMargin))
        ? parsedExpiry
        : null;
    _backgroundedAt = null;
    if (!isRecovery) {
      _recoveryInProgress = false;
      _countedPrematureEofRetry = false;
      _consecutivePrematureEofRetries = 0;
      _lastPrematureEofPositionMs = null;
    }
  }

  /// 记录进入后台的时间点（仅首次记录，避免连续生命周期回调覆盖）。
  void onBackground() {
    _backgroundedAt ??= _now();
  }

  /// 手动拖动进度条后重置提前 EOF 计数，避免后续新位置的断流受历史计数影响。
  void onManualSeek() {
    _consecutivePrematureEofRetries = 0;
    _lastPrematureEofPositionMs = null;
  }

  /// 播放进度推进超过上次提前 EOF 位置一定距离后，清零重试计数。
  void onPosition(int positionMs) {
    if (_recoveryInProgress) return;
    final lastFailure = _lastPrematureEofPositionMs;
    if (lastFailure != null &&
        positionMs >= lastFailure + progressResetDistance.inMilliseconds) {
      _consecutivePrematureEofRetries = 0;
      _lastPrematureEofPositionMs = null;
    }
  }

  /// 判断当前签名链接是否已过期或临近过期。
  bool isUrlExpired([DateTime? at]) {
    final expiry = _urlExpiry;
    if (expiry == null) return false;
    final current = (at ?? _now()).toUtc();
    return !current.add(expirySafetyMargin).isBefore(expiry);
  }

  /// 切回前台时判断是否需要主动刷新播放链接；若需要，会原子进入恢复中状态。
  bool tryBeginResumeRefresh() {
    final backgroundedAt = _backgroundedAt;
    _backgroundedAt = null;
    if (!_isVodNetwork || _recoveryInProgress || backgroundedAt == null) {
      return false;
    }

    final current = _now().toUtc();
    final shouldRefresh = _urlExpiry != null
        ? isUrlExpired(current)
        : current.difference(backgroundedAt.toUtc()) >=
              fallbackBackgroundRefreshThreshold;
    if (!shouldRefresh) {
      return false;
    }

    _recoveryInProgress = true;
    _countedPrematureEofRetry = false;
    return true;
  }

  /// 用户从暂停态手动点击继续播放时，若签名链接已过期则直接触发刷新。
  bool tryBeginExpiredPlayRefresh() {
    final loadedAt = _loadedAt;
    if (!_isVodNetwork ||
        _recoveryInProgress ||
        loadedAt == null ||
        _now().toUtc().difference(loadedAt) < const Duration(seconds: 30) ||
        !isUrlExpired()) {
      return false;
    }
    _backgroundedAt = null;
    _recoveryInProgress = true;
    _countedPrematureEofRetry = false;
    return true;
  }

  /// 处理播放器上报的 `completed`（mpv `eof-reached`）事件。
  CompletedAction onCompleted({
    required int positionMs,
    required int durationMs,
    required bool isVodNetwork,
  }) {
    if (!isVodNetwork) {
      return CompletedAction.complete;
    }
    if (_recoveryInProgress) {
      return CompletedAction.ignore;
    }
    if (durationMs <= 0) {
      return CompletedAction.complete;
    }
    final remainingMs = durationMs - positionMs;
    if (remainingMs <= prematureEofThreshold.inMilliseconds) {
      return CompletedAction.complete;
    }
    if (_consecutivePrematureEofRetries >= maxPrematureEofRetries) {
      return CompletedAction.complete;
    }

    _recoveryInProgress = true;
    _countedPrematureEofRetry = true;
    _consecutivePrematureEofRetries += 1;
    _lastPrematureEofPositionMs = positionMs;
    return CompletedAction.recover;
  }

  /// 错误监听触发恢复前加锁，避免与提前 EOF 或回前台刷新并发重入。
  bool tryBeginErrorRecovery() {
    if (_recoveryInProgress) return false;
    _recoveryInProgress = true;
    _countedPrematureEofRetry = false;
    return true;
  }

  /// 结束一次恢复流程。
  void finishRecovery({required bool succeeded}) {
    final counted = _countedPrematureEofRetry;
    _countedPrematureEofRetry = false;
    _recoveryInProgress = false;
    if (!succeeded && counted && _consecutivePrematureEofRetries > 0) {
      // 刷新失败（如断网）时回退本次计数，避免用户恢复网络后重试额度耗尽。
      _consecutivePrematureEofRetries -= 1;
    }
  }

  /// 释放或彻底重置播放器时清空全部状态。
  void reset() {
    _isVodNetwork = false;
    _urlExpiry = null;
    _loadedAt = null;
    _backgroundedAt = null;
    _recoveryInProgress = false;
    _countedPrematureEofRetry = false;
    _consecutivePrematureEofRetries = 0;
    _lastPrematureEofPositionMs = null;
  }

  /// 判断 mpv/FFmpeg 错误日志是否属于可尝试重连/刷新链接的网络或流中断错误。
  static bool isRecoverableNetworkError(String event) {
    return event.startsWith('Failed to open https://') ||
        event.startsWith('Failed to open http://') ||
        event.startsWith('Can not open external file https://') ||
        event.startsWith('Can not open external file http://') ||
        event.startsWith('tcp: ffurl_read returned ') ||
        event.contains('Stream ends prematurely') ||
        event.contains('HTTP error 403') ||
        event.contains('HTTP error 410') ||
        event.contains('partial file') ||
        event.startsWith('tls: ');
  }

  /// 从一组 URL（如 DASH 音视频双流）中提取最早的过期时间（UTC）。
  static DateTime? earliestExpiry(Iterable<String?> urls) {
    DateTime? earliest;
    for (final url in urls) {
      final expiry = parseUrlExpiry(url);
      if (expiry != null && (earliest == null || expiry.isBefore(earliest))) {
        earliest = expiry;
      }
    }
    return earliest;
  }

  /// 从单个播放地址（或 mpv `edl://` 组合串）中解析签名过期时间（UTC）。
  ///
  /// 支持：
  /// - B 站常见 `deadline=<unix_sec>`
  /// - 通用 `expires=<unix_sec>` / `expire=<unix_sec>`
  /// - Akamai `hdnts=exp=<unix_sec>~hmac=...`
  /// - `proxy-tf` 包装的 `?url=<encoded_url>`
  /// - 多段 `edl://...%<len>%<url>...`
  static DateTime? parseUrlExpiry(String? rawUrl) {
    if (rawUrl == null || rawUrl.isEmpty) return null;
    if (rawUrl.startsWith('edl://')) {
      return earliestExpiry(_extractEdlUrls(rawUrl));
    }
    return _parseSingleUrlExpiry(rawUrl, depth: 0);
  }

  static DateTime? _parseSingleUrlExpiry(String rawUrl, {required int depth}) {
    if (depth > 2) return null;
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || !uri.hasScheme) return null;

    final params = uri.queryParameters;
    DateTime? earliest;

    void considerEpoch(String? raw) {
      final ts = _parseEpochTimestamp(raw);
      if (ts != null && (earliest == null || ts.isBefore(earliest!))) {
        earliest = ts;
      }
    }

    considerEpoch(params['deadline']);
    considerEpoch(params['expires']);
    considerEpoch(params['expire']);

    final hdnts = params['hdnts'];
    if (hdnts != null && hdnts.isNotEmpty) {
      for (final part in hdnts.split('~')) {
        if (part.startsWith('exp=')) {
          considerEpoch(part.substring(4));
        }
      }
    }

    final nested = params['url'];
    if (nested != null && nested.isNotEmpty) {
      final nestedExpiry = _parseSingleUrlExpiry(nested, depth: depth + 1);
      if (nestedExpiry != null &&
          (earliest == null || nestedExpiry.isBefore(earliest!))) {
        earliest = nestedExpiry;
      }
    }

    return earliest;
  }

  static DateTime? _parseEpochTimestamp(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final value = int.tryParse(raw);
    if (value == null || value <= 0) return null;
    // 兼容毫秒级时间戳（>= 1e12）与秒级时间戳。
    final ms = value >= 1000000000000 ? value : value * 1000;
    return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }

  static Iterable<String> _extractEdlUrls(String edl) sync* {
    var index = 0;
    while (index < edl.length) {
      final percent = edl.indexOf('%', index);
      if (percent == -1) break;
      final endLen = edl.indexOf('%', percent + 1);
      if (endLen == -1) break;
      final len = int.tryParse(edl.substring(percent + 1, endLen));
      if (len == null || len <= 0 || endLen + 1 + len > edl.length) {
        index = percent + 1;
        continue;
      }
      final candidate = edl.substring(endLen + 1, endLen + 1 + len);
      if (candidate.startsWith('http://') || candidate.startsWith('https://')) {
        yield candidate;
      }
      index = endLen + 1 + len;
    }
  }
}
