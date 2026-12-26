// dart format width=200
abstract final class SponsorBlockApi {
  static const String server = 'https://bsb.prts.cc';
  static const String bsbUrl = 'https://github.com/BilibiliSponsorBlock/plugin';

  static const String skipSegments = 'skipSegments';
  static const String voteOnSponsorTime = 'voteOnSponsorTime';
  static const String viewedVideoSponsorTime = 'viewedVideoSponsorTime';
  static const String portVideo = 'portVideo';

  static const String userInfo = 'userInfo';
  static const String ready = 'ready';

  static final _trailingSlashes = RegExp(r'/+$');

  /// 规范化服务器地址：去除首尾空白与末尾 `/`，并将已停服的 `bsbsb.top` 迁移至新默认地址。
  static String normalizeServer(String? raw) {
    final trimmed = raw?.trim().replaceFirst(_trailingSlashes, '');
    if (trimmed == null || trimmed.isEmpty) {
      return server;
    }
    final host = Uri.tryParse(trimmed)?.host.toLowerCase();
    if (host == 'bsbsb.top' || host == 'www.bsbsb.top') {
      return server;
    }
    return trimmed;
  }
}
