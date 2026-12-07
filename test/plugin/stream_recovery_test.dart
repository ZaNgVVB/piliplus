import 'package:PiliPlus/plugin/pl_player/utils/stream_recovery.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('StreamRecovery URL expiry parsing', () {
    test('parses deadline from standard Bilibili upos URL', () {
      const deadline = 1765000000;
      final expiry = StreamRecovery.parseUrlExpiry(
        'https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/01/video.m4s'
        '?e=ig8euxZM2rNcNbdlhoNvNC8BqJIzNbfq&deadline=$deadline&os=cosbv',
      );
      expect(
        expiry,
        DateTime.fromMillisecondsSinceEpoch(deadline * 1000, isUtc: true),
      );
    });

    test('parses exp from encoded Akamai hdnts parameter', () {
      const exp = 1765003600;
      final expiry = StreamRecovery.parseUrlExpiry(
        'https://upos-hz-mirrorakam.akamaized.net/upgcxcode/01/video.m4s'
        '?os=akam&hdnts=st%3D1765000000~exp%3D$exp~hmac%3Dabc',
      );
      expect(
        expiry,
        DateTime.fromMillisecondsSinceEpoch(exp * 1000, isUtc: true),
      );
    });

    test('parses nested proxy-tf url parameter', () {
      const deadline = 1765007200;
      final inner = Uri.encodeQueryComponent(
        'https://node.mcdn.bilivideo.cn:4483/v1/resource/video.m4s?deadline=$deadline',
      );
      final expiry = StreamRecovery.parseUrlExpiry(
        'https://proxy-tf-all-ws.bilivideo.com?url=$inner',
      );
      expect(
        expiry,
        DateTime.fromMillisecondsSinceEpoch(deadline * 1000, isUtc: true),
      );
    });

    test('parses earliest expiry across edl segments and DASH pairs', () {
      const seg1 =
          'https://upos-sz-mirrorali.bilivideo.com/v1.m4s?deadline=1765007200';
      const seg2 =
          'https://upos-sz-mirrorali.bilivideo.com/v2.m4s?deadline=1765003600';
      const edl =
          'edl://!no_chapters;'
          '%${seg1.length}%$seg1,length=10.0;'
          '%${seg2.length}%$seg2,length=10.0;';
      const audio =
          'https://upos-sz-mirrorali.bilivideo.com/a1.m4s?expires=1765001800';

      expect(
        StreamRecovery.earliestExpiry([edl, audio]),
        DateTime.fromMillisecondsSinceEpoch(1765001800 * 1000, isUtc: true),
      );
    });

    test('returns null for missing or invalid expiry parameters', () {
      expect(StreamRecovery.parseUrlExpiry(null), isNull);
      expect(StreamRecovery.parseUrlExpiry(''), isNull);
      expect(StreamRecovery.parseUrlExpiry('/local/video.m4s'), isNull);
      expect(
        StreamRecovery.parseUrlExpiry(
          'https://example.com/video.m4s?deadline=abc',
        ),
        isNull,
      );
    });
  });

  group('StreamRecovery foreground resume & manual play refresh', () {
    test('refreshes proactively when URL expires during 1h background', () {
      var now = DateTime.utc(2026, 12, 7, 10, 0, 0);
      final deadlineSec =
          now.add(const Duration(minutes: 60)).millisecondsSinceEpoch ~/ 1000;
      final recovery = StreamRecovery(now: () => now)
        ..onSourceLoaded(
          urls: ['https://upos.bilivideo.com/v.m4s?deadline=$deadlineSec'],
          isVodNetwork: true,
        )
        ..onBackground();

      // 1 hour later: deadline reached -> proactively refresh.
      now = now.add(const Duration(hours: 1));
      expect(recovery.tryBeginResumeRefresh(), isTrue);
      expect(recovery.isRecoveryInProgress, isTrue);

      // Idempotent while recovery is in flight / after background state consumed.
      expect(recovery.tryBeginResumeRefresh(), isFalse);
      recovery.finishRecovery(succeeded: true);
      expect(recovery.tryBeginResumeRefresh(), isFalse);
    });

    test('skips proactive refresh when URL still has plenty of TTL left', () {
      var now = DateTime.utc(2026, 12, 7, 10, 0, 0);
      final deadlineSec =
          now.add(const Duration(hours: 2)).millisecondsSinceEpoch ~/ 1000;
      final recovery = StreamRecovery(now: () => now)
        ..onSourceLoaded(
          urls: ['https://upos.bilivideo.com/v.m4s?deadline=$deadlineSec'],
          isVodNetwork: true,
        )
        ..onBackground();

      now = now.add(const Duration(hours: 1));
      expect(recovery.tryBeginResumeRefresh(), isFalse);
      expect(recovery.isRecoveryInProgress, isFalse);
    });

    test(
      'falls back to background duration threshold when URL has no expiry',
      () {
        var now = DateTime.utc(2026, 12, 7, 10, 0, 0);
        final recovery = StreamRecovery(now: () => now)
          ..onSourceLoaded(
            urls: ['https://upos.bilivideo.com/v.m4s?token=opaque'],
            isVodNetwork: true,
          )
          ..onBackground();

        now = now.add(const Duration(minutes: 20));
        expect(recovery.tryBeginResumeRefresh(), isFalse);

        recovery.onBackground();
        now = now.add(const Duration(hours: 1));
        expect(recovery.tryBeginResumeRefresh(), isTrue);
      },
    );

    test(
      'ignores already-expired timestamps on fresh load (clock skew guard)',
      () {
        var now = DateTime.utc(2026, 12, 7, 15, 0, 0);
        final pastDeadline =
            now.subtract(const Duration(hours: 2)).millisecondsSinceEpoch ~/
            1000;
        final recovery = StreamRecovery(now: () => now)
          ..onSourceLoaded(
            urls: ['https://upos.bilivideo.com/v.m4s?deadline=$pastDeadline'],
            isVodNetwork: true,
          );

        expect(recovery.urlExpiry, isNull);
        expect(recovery.isUrlExpired(), isFalse);

        // Should not loop on manual play even after 30s.
        now = now.add(const Duration(minutes: 5));
        expect(recovery.tryBeginExpiredPlayRefresh(), isFalse);
      },
    );

    test('refreshes on manual play when paused in foreground past expiry', () {
      var now = DateTime.utc(2026, 12, 7, 10, 0, 0);
      final deadlineSec =
          now.add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000;
      final recovery = StreamRecovery(now: () => now)
        ..onSourceLoaded(
          urls: ['https://upos.bilivideo.com/v.m4s?deadline=$deadlineSec'],
          isVodNetwork: true,
        );

      expect(recovery.tryBeginExpiredPlayRefresh(), isFalse);

      now = now.add(const Duration(minutes: 59));
      expect(recovery.tryBeginExpiredPlayRefresh(), isTrue);
      expect(recovery.isRecoveryInProgress, isTrue);
    });
  });

  group('StreamRecovery premature EOF handling', () {
    test(
      'intercepts premature EOF mid-video and allows genuine completion',
      () {
        final recovery = StreamRecovery()
          ..onSourceLoaded(
            urls: ['https://upos.bilivideo.com/v.m4s'],
            isVodNetwork: true,
          );

        // Mid-video EOF at 5:00 / 20:00 -> recover instead of jumping episode.
        expect(
          recovery.onCompleted(
            positionMs: 300000,
            durationMs: 1200000,
            isVodNetwork: true,
          ),
          CompletedAction.recover,
        );

        // Concurrent stale EOF while refresh is running -> ignored.
        expect(
          recovery.onCompleted(
            positionMs: 300000,
            durationMs: 1200000,
            isVodNetwork: true,
          ),
          CompletedAction.ignore,
        );

        recovery.finishRecovery(succeeded: true);

        // Genuine end within threshold (19:58 / 20:00) -> complete normally.
        expect(
          recovery.onCompleted(
            positionMs: 1198000,
            durationMs: 1200000,
            isVodNetwork: true,
          ),
          CompletedAction.complete,
        );
      },
    );

    test('caps consecutive premature EOF retries at the same position', () {
      final recovery = StreamRecovery(maxPrematureEofRetries: 2)
        ..onSourceLoaded(
          urls: ['https://upos.bilivideo.com/v.m4s'],
          isVodNetwork: true,
        );

      // Attempt 1
      expect(
        recovery.onCompleted(
          positionMs: 590000,
          durationMs: 600000,
          isVodNetwork: true,
        ),
        CompletedAction.recover,
      );
      recovery
        ..onSourceLoaded(
          urls: ['https://upos.bilivideo.com/v_fresh1.m4s'],
          isVodNetwork: true,
          isRecovery: true,
        )
        ..finishRecovery(succeeded: true);

      // Attempt 2 at same spot
      expect(
        recovery.onCompleted(
          positionMs: 590000,
          durationMs: 600000,
          isVodNetwork: true,
        ),
        CompletedAction.recover,
      );
      recovery
        ..onSourceLoaded(
          urls: ['https://upos.bilivideo.com/v_fresh2.m4s'],
          isVodNetwork: true,
          isRecovery: true,
        )
        ..finishRecovery(succeeded: true);

      // Attempt 3 without advancing -> falls through to complete.
      expect(
        recovery.onCompleted(
          positionMs: 590000,
          durationMs: 600000,
          isVodNetwork: true,
        ),
        CompletedAction.complete,
      );
    });

    test('resets retry budget after playback advances or user seeks', () {
      final recovery = StreamRecovery(maxPrematureEofRetries: 1)
        ..onSourceLoaded(
          urls: ['https://upos.bilivideo.com/v.m4s'],
          isVodNetwork: true,
        );

      expect(
        recovery.onCompleted(
          positionMs: 100000,
          durationMs: 600000,
          isVodNetwork: true,
        ),
        CompletedAction.recover,
      );
      recovery
        ..onSourceLoaded(
          urls: ['https://upos.bilivideo.com/v2.m4s'],
          isVodNetwork: true,
          isRecovery: true,
        )
        ..finishRecovery(succeeded: true)
        // Advancing 4s past failure position resets retry budget.
        ..onPosition(104000);

      expect(
        recovery.onCompleted(
          positionMs: 200000,
          durationMs: 600000,
          isVodNetwork: true,
        ),
        CompletedAction.recover,
      );
      recovery
        ..finishRecovery(succeeded: true)
        // Manual seek also resets retry budget.
        ..onManualSeek();

      expect(
        recovery.onCompleted(
          positionMs: 250000,
          durationMs: 600000,
          isVodNetwork: true,
        ),
        CompletedAction.recover,
      );
    });

    test('failed network refresh does not burn retry budget', () {
      final recovery = StreamRecovery(maxPrematureEofRetries: 1)
        ..onSourceLoaded(
          urls: ['https://upos.bilivideo.com/v.m4s'],
          isVodNetwork: true,
        );

      expect(
        recovery.onCompleted(
          positionMs: 100000,
          durationMs: 600000,
          isVodNetwork: true,
        ),
        CompletedAction.recover,
      );
      recovery.finishRecovery(succeeded: false);

      // Once network returns, recovery is still allowed.
      expect(
        recovery.onCompleted(
          positionMs: 100000,
          durationMs: 600000,
          isVodNetwork: true,
        ),
        CompletedAction.recover,
      );
    });

    test('failed error recovery does not reset prior premature EOF count', () {
      final recovery = StreamRecovery(maxPrematureEofRetries: 1)
        ..onSourceLoaded(
          urls: ['https://upos.bilivideo.com/v.m4s'],
          isVodNetwork: true,
        );

      expect(
        recovery.onCompleted(
          positionMs: 100000,
          durationMs: 600000,
          isVodNetwork: true,
        ),
        CompletedAction.recover,
      );
      recovery.finishRecovery(succeeded: true);

      expect(recovery.tryBeginErrorRecovery(), isTrue);
      recovery.finishRecovery(succeeded: false);

      // Retry budget from the earlier premature EOF remains exhausted.
      expect(
        recovery.onCompleted(
          positionMs: 100000,
          durationMs: 600000,
          isVodNetwork: true,
        ),
        CompletedAction.complete,
      );
    });

    test('does not intercept live streams or local file sources', () {
      final recovery = StreamRecovery();
      expect(
        recovery.onCompleted(
          positionMs: 10000,
          durationMs: 600000,
          isVodNetwork: false,
        ),
        CompletedAction.complete,
      );
    });
  });

  group('StreamRecovery.isRecoverableNetworkError', () {
    test('recognizes disconnect, truncation, TLS, and 403/410 errors', () {
      expect(
        StreamRecovery.isRecoverableNetworkError(
          'https: Stream ends prematurely at 54205, should be 180686',
        ),
        isTrue,
      );
      expect(
        StreamRecovery.isRecoverableNetworkError(
          'https: HTTP error 403 Forbidden',
        ),
        isTrue,
      );
      expect(
        StreamRecovery.isRecoverableNetworkError(
          'stream 0, offset 0xd3d8: partial file',
        ),
        isTrue,
      );
      expect(
        StreamRecovery.isRecoverableNetworkError(
          'tcp: ffurl_read returned 0xdfb9b0bb',
        ),
        isTrue,
      );
      expect(
        StreamRecovery.isRecoverableNetworkError(
          'tls: The specified session has been invalidated',
        ),
        isTrue,
      );
      expect(
        StreamRecovery.isRecoverableNetworkError(
          'Failed to open https://upos.bilivideo.com/v.m4s',
        ),
        isTrue,
      );
    });

    test('ignores non-network codec and playback errors', () {
      expect(
        StreamRecovery.isRecoverableNetworkError('Could not open codec h264'),
        isFalse,
      );
      expect(
        StreamRecovery.isRecoverableNetworkError(
          'Invalid NAL unit size (529 > 502).',
        ),
        isFalse,
      );
    });
  });
}
