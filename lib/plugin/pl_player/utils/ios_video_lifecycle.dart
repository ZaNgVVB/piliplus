/// iOS 前后台切换时的视频解码器生命周期管理，避免失效的 VideoToolbox 会话持续回退到软解。
///
/// - 暂停态退后台（退后台自动暂停或已手动暂停）：保留视频轨和内存缓冲，仅在真正进入
///   后台后回前台时重建硬解解码器，避免关闭视频轨清空 demuxer 缓存导致重新拉流加载；
/// - 后台继续播放音频：退后台前关闭视频轨避免后台解码/渲染，回前台后再恢复视频轨。
class IOSVideoLifecycle {
  IOSVideoLifecycle({
    required this.isPlaying,
    required this.videoTrack,
    required this.setPlaying,
    required this.setVideoTrack,
    required this.reinitVideoDecoder,
    required this.onError,
  });

  final bool Function() isPlaying;
  final String Function() videoTrack;
  final Future<void> Function(bool playing) setPlaying;
  final Future<void> Function(String track) setVideoTrack;
  final Future<void> Function() reinitVideoDecoder;
  final void Function(Object error, StackTrace stack) onError;

  Future<void> _pending = Future.value();
  bool _suspended = false;
  bool _resumePlayback = false;
  bool _reinitDecoder = false;
  String? _videoTrack;
  int _generation = 0;
  bool _disposed = false;

  /// 是否在退后台时自动暂停并计划于回前台后自动恢复播放。
  bool get willResumePlayback => _resumePlayback;

  bool _hasActiveVideoTrack() {
    final track = videoTrack();
    return track.isNotEmpty && track != 'no';
  }

  Future<void> suspend({
    required bool pausePlayback,
    required bool releaseVideo,
    required bool keepVideo,
    bool canDetachVideo = true,
    bool enteredBackground = true,
  }) {
    if (_disposed || keepVideo) return _pending;
    if (_suspended) {
      // 从 inactive 真正进入后台（hidden/paused）时再标记需要重建解码器，
      // 避免下拉控制中心等短暂失焦触发不必要的重建。
      if (enteredBackground &&
          releaseVideo &&
          _videoTrack == null &&
          !_reinitDecoder &&
          _hasActiveVideoTrack()) {
        _reinitDecoder = true;
      }
      return _pending;
    }

    _suspended = true;
    final playing = isPlaying();
    final willPause = pausePlayback && playing;
    _resumePlayback |= willPause;
    final keepPlayingInBackground = !pausePlayback && playing;

    if (releaseVideo) {
      if (keepPlayingInBackground) {
        if (canDetachVideo && _videoTrack == null) {
          final track = videoTrack();
          if (track.isNotEmpty && track != 'no') _videoTrack = track;
        }
      } else if (enteredBackground && _hasActiveVideoTrack()) {
        _reinitDecoder = true;
      }
    }

    if (!willPause && _videoTrack == null) {
      return _pending;
    }
    return _enqueue(background: true);
  }

  Future<void> resume() {
    if (_disposed || !_suspended) return _pending;
    _suspended = false;
    return _enqueue(background: false);
  }

  bool _isCurrent(int generation) => !_disposed && generation == _generation;

  Future<void> _enqueue({required bool background}) {
    final generation = _generation;
    return _pending = _pending.then((_) async {
      if (!_isCurrent(generation)) return;
      try {
        if (background) {
          if (!_suspended) return;
          if (_resumePlayback && isPlaying()) await setPlaying(false);
          if (!_isCurrent(generation) || !_suspended) return;
          if (_videoTrack != null && videoTrack() != 'no') {
            await setVideoTrack('no');
          }
        } else {
          if (_suspended) return;
          if (_videoTrack case final track?) {
            await setVideoTrack(track);
          } else if (_reinitDecoder) {
            await reinitVideoDecoder();
          }
          if (!_isCurrent(generation) || _suspended) return;
          if (_resumePlayback && !isPlaying()) await setPlaying(true);
          if (!_isCurrent(generation) || _suspended) return;
          _videoTrack = null;
          _reinitDecoder = false;
          _resumePlayback = false;
        }
      } catch (error, stack) {
        if (_isCurrent(generation)) onError(error, stack);
      }
    });
  }

  /// 换源后不能把上一段视频的轨道和播放状态恢复到新视频。
  void reset() {
    _generation++;
    _suspended = false;
    _resumePlayback = false;
    _reinitDecoder = false;
    _videoTrack = null;
  }

  void dispose() {
    _disposed = true;
    reset();
  }
}
