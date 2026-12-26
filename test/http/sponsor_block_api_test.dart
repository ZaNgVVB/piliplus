import 'package:PiliPlus/http/sponsor_block_api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('uses active community server and ready endpoint by default', () {
    expect(SponsorBlockApi.server, 'https://bsb.prts.cc');
    expect(SponsorBlockApi.ready, 'ready');
    expect(SponsorBlockApi.normalizeServer(null), SponsorBlockApi.server);
    expect(SponsorBlockApi.normalizeServer('   '), SponsorBlockApi.server);
  });

  test(
    'migrates discontinued bsbsb.top hosts to the current default server',
    () {
      expect(
        SponsorBlockApi.normalizeServer('https://www.bsbsb.top'),
        SponsorBlockApi.server,
      );
      expect(
        SponsorBlockApi.normalizeServer('https://www.bsbsb.top/'),
        SponsorBlockApi.server,
      );
      expect(
        SponsorBlockApi.normalizeServer('https://bsbsb.top'),
        SponsorBlockApi.server,
      );
      expect(
        SponsorBlockApi.normalizeServer('  HTTPS://WWW.BSBSB.TOP///  '),
        SponsorBlockApi.server,
      );
    },
  );

  test(
    'preserves custom servers while trimming whitespace and trailing slashes',
    () {
      expect(
        SponsorBlockApi.normalizeServer('https://bsb.prts.cc/'),
        'https://bsb.prts.cc',
      );
      expect(
        SponsorBlockApi.normalizeServer('  https://mirror.example.com/bsb/// '),
        'https://mirror.example.com/bsb',
      );
    },
  );
}
