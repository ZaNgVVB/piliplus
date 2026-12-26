import 'package:PiliPlus/models/common/video/cdn_type.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const cosov =
      'https://upos-sz-mirrorcosov.bilivideo.com/upgcxcode/01/video.m4s'
      '?os=cosovbv&upsig=cosov-signature';
  const akamai =
      'https://upos-hz-mirrorakam.akamaized.net/upgcxcode/01/video.m4s'
      '?os=akam&upsig=akamai-signature&hdnts=exp%3D123~hmac%3Dabc&x=one%2btwo';
  const mcdn = 'https://example.mcdn.bilivideo.cn:4483/v1/resource/video.m4s';

  setUp(() {
    VideoUtils.cdnService = CDNService.akamai;
    VideoUtils.disableAudioCDN = false;
  });

  test('Akamai selects its signed backup without changing any bytes', () {
    expect(VideoUtils.getCdnUrl([cosov, akamai]), akamai);
  });

  test('Akamai keeps a signed primary URL', () {
    expect(VideoUtils.getCdnUrl([akamai, cosov]), akamai);
  });

  test('Akamai finds its backup after a relay URL', () {
    expect(VideoUtils.getCdnUrl([mcdn, cosov, akamai]), akamai);
  });

  test('missing Akamai backup preserves the original primary URL', () {
    expect(VideoUtils.getCdnUrl([cosov]), cosov);
    expect(VideoUtils.getCdnUrl([mcdn, cosov]), mcdn);
  });

  test('Akamai selects the signed audio backup too', () {
    expect(VideoUtils.getCdnUrl([cosov, akamai], isAudio: true), akamai);
  });

  test('disabled audio CDN still keeps the original audio mirror', () {
    VideoUtils.disableAudioCDN = true;
    expect(VideoUtils.getCdnUrl([cosov, akamai], isAudio: true), cosov);
    expect(VideoUtils.getCdnUrl([cosov, akamai]), akamai);
  });

  test('base and backup selection retain their existing behavior', () {
    expect(
      VideoUtils.getCdnUrl([
        mcdn,
        cosov,
        akamai,
      ], defaultCDNService: CDNService.baseUrl),
      mcdn,
    );
    expect(
      VideoUtils.getCdnUrl([
        mcdn,
        cosov,
        akamai,
      ], defaultCDNService: CDNService.backupUrl),
      cosov,
    );
  });

  test('other configured mirrors retain their existing behavior', () {
    expect(
      VideoUtils.getCdnUrl([cosov, akamai], defaultCDNService: CDNService.ali),
      Uri.parse(cosov).replace(host: CDNService.ali.host).toString(),
    );
  });

  test('Akamai hostname must match exactly', () {
    const lookalike =
        'https://upos-hz-mirrorakam.akamaized.net.example.com/video.m4s';
    expect(VideoUtils.getCdnUrl([cosov, lookalike, akamai]), akamai);
    expect(VideoUtils.getCdnUrl([cosov, lookalike]), cosov);
  });

  test('mcdn /upgcxcode/ fallback strips non-standard port and uses https', () {
    const mcdnUpgcxcode =
        'https://xy1x2x3x4xy.mcdn.bilivideo.cn:4483/upgcxcode/01/audio.m4s'
        '?os=mcdn&og=ali&mcdnid=50066452&orderid=1,3';
    const httpMcdnUpgcxcode =
        'http://1.2.3.4:4480/upgcxcode/01/audio.m4s?os=mcdn&orderid=1,3';

    expect(
      VideoUtils.getCdnUrl(
        [mcdn, mcdnUpgcxcode],
        defaultCDNService: CDNService.cos,
        isAudio: true,
      ),
      'https://${CDNService.cos.host}/upgcxcode/01/audio.m4s'
      '?os=mcdn&og=ali&mcdnid=50066452&orderid=1,3',
    );
    expect(
      VideoUtils.getCdnUrl(
        [mcdn, mcdnUpgcxcode],
        defaultCDNService: CDNService.backupUrl,
      ),
      'https://${CDNService.ali.host}/upgcxcode/01/audio.m4s'
      '?os=mcdn&og=ali&mcdnid=50066452&orderid=1,3',
    );
    expect(
      VideoUtils.getCdnUrl(
        [httpMcdnUpgcxcode],
        defaultCDNService: CDNService.cos,
      ),
      'https://${CDNService.cos.host}/upgcxcode/01/audio.m4s'
      '?os=mcdn&orderid=1,3',
    );
  });

  test('disabled audio CDN mcdn fallback does not reuse configured mirror', () {
    const mcdnUpgcxcode =
        'https://xy1x2x3x4xy.mcdn.bilivideo.cn:4483/upgcxcode/01/audio.m4s'
        '?os=mcdn&orderid=1,3';
    VideoUtils.disableAudioCDN = true;

    expect(
      VideoUtils.getCdnUrl(
        [mcdn, mcdnUpgcxcode],
        defaultCDNService: CDNService.akamai,
        isAudio: true,
      ),
      'https://${CDNService.ali.host}/upgcxcode/01/audio.m4s'
      '?os=mcdn&orderid=1,3',
    );
  });
}
