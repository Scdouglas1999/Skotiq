import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_remote_protocol/host.dart';
import 'package:skotiq_remote_protocol/wire.dart';

// The JSON each socket frame puts on the wire. The web dashboard and tools read
// these frames too, so a change here is a protocol change.
void main() {
  final at = DateTime.utc(2026, 11, 30, 21, 4, 5, 6);
  const atWord = '2026-11-30T21:04:05.006Z';

  group('event socket', () {
    test('an event frame wraps the event JSON', () {
      final event = {'eventType': 'X', 'seq': 3};
      expect(eventSocketEventFrame(event), {
        'type': 'event',
        'eventType': 'X',
        'seq': 3,
      });
      final replayed = eventSocketEventFrame(event, replay: true);
      expect(replayed, {
        'type': 'event',
        'replay': true,
        'eventType': 'X',
        'seq': 3,
      });
      expect(isReplayedEventFrame(replayed), isTrue);
      expect(isReplayedEventFrame(eventSocketEventFrame(event)), isFalse);
    });

    test('heartbeats carry the send time', () {
      expect(EventSocketHeartbeat.ping(at).toJson(), {
        'type': 'ping',
        'timestamp': atWord,
      });
      expect(EventSocketHeartbeat.pong(at).toJson(), {
        'type': 'pong',
        'timestamp': atWord,
      });
    });

    test('resync_required names the reason, cursor and instance', () {
      final frame = ResyncRequiredFrame.of(
        ResyncReason.missedTooMany,
        currentSeq: 40,
        currentInstance: 'i-1',
        oldestRetainedSeq: 12,
      ).toJson();
      expect(frame, {
        'type': 'resync_required',
        'reason': 'missed_too_many',
        'currentSeq': 40,
        'currentInstance': 'i-1',
        'oldestRetainedSeq': 12,
      });
      expect(
        ResyncRequiredFrame.of(
          ResyncReason.instanceChanged,
          currentSeq: 0,
          currentInstance: 'i-2',
        ).toJson(),
        {
          'type': 'resync_required',
          'reason': 'instance_changed',
          'currentSeq': 0,
          'currentInstance': 'i-2',
        },
      );
      final read = ResyncRequiredFrame.fromJson(frame);
      expect(read.reason, 'missed_too_many');
      expect(read.currentSeq, 40);
      expect(read.currentInstance, 'i-1');
      expect(read.oldestRetainedSeq, 12);
      expect(
        ResyncRequiredFrame.fromJson({'type': 'resync_required'}).reason,
        'unknown',
      );
    });

    test('collaboration frames', () {
      const state = LiveCollaborationState(
        preview: null,
        sessionHandoff: null,
        viewers: [],
        chat: [],
        annotations: [],
      );
      expect(const CollaborationStateFrame(state).toJson(), {
        'type': 'collaboration_state',
        'state': state.toJson(),
      });
      expect(const EventSocketErrorFrame('no').toJson(), {
        'type': 'error',
        'message': 'no',
      });
      expect(
        const CollaborationJoinFrame(
          name: 'Phone',
          viewerId: 'v',
          deviceName: 'Pixel',
        ).toJson(),
        {
          'type': 'collaboration.join',
          'viewerId': 'v',
          'deviceName': 'Pixel',
          'name': 'Phone',
        },
      );
      expect(
        const CollaborationJoinFrame(
          name: 'Phone',
          viewerId: '',
          deviceName: '',
        ).toJson(),
        {'type': 'collaboration.join', 'name': 'Phone'},
      );
      final join = CollaborationJoinFrame.fromJson({
        'type': 'collaboration.join',
        'name': 'N',
        'viewerId': 'v',
        'deviceName': 7,
      });
      expect((join.name, join.viewerId, join.deviceName), ('N', 'v', null));
      expect(
        () => CollaborationJoinFrame.fromJson({'name': 7}),
        throwsA(isA<TypeError>()),
      );
      expect(const CollaborationLeaveFrame(viewerId: 'v').toJson(), {
        'type': 'collaboration.leave',
        'viewerId': 'v',
      });
    });

    test('every frame type has its own word', () {
      final words = EventSocketFrameType.values.map((t) => t.word).toList();
      expect(words.toSet(), hasLength(words.length));
      for (final type in EventSocketFrameType.values) {
        expect(EventSocketFrameType.of({'type': type.word}), type);
      }
      expect(EventSocketFrameType.of({'type': 'other'}), isNull);
    });
  });

  group('live view', () {
    test('subscribe writes only the settings it sets', () {
      expect(const LiveViewSubscribe(deviceId: 'cam').toJson(), {
        'type': 'subscribe',
        'deviceId': 'cam',
      });
      expect(
        const LiveViewSubscribe(
          deviceId: 'cam',
          maxDim: 512,
          maxFps: 1.5,
          jpegQuality: 60,
          region: LiveViewRegion(x: 1, y: 2, width: 3, height: 4),
        ).toJson(),
        {
          'type': 'subscribe',
          'deviceId': 'cam',
          'maxDim': 512,
          'maxFps': 1.5,
          'jpegQuality': 60,
          'region': {'x': 1, 'y': 2, 'w': 3, 'h': 4},
        },
      );
    });

    test('a subscribe is read leniently and refused with a code', () {
      final read = LiveViewSubscribe.fromJson({
        'type': 'subscribe',
        'deviceId': 'cam',
        'maxDim': 99.7,
        'maxFps': 'fast',
        'jpegQuality': 80,
      });
      expect(read.maxDim, 99);
      expect(read.maxFps, isNull);
      expect(read.jpegQuality, 80);
      expect(
        () => LiveViewSubscribe.fromJson({'deviceId': ''}),
        throwsA(
          isA<LiveViewRequestError>()
              .having((e) => e.toFrame().toJson(), 'frame', {
                'type': 'error',
                'code': 'bad_subscribe',
                'message': 'subscribe requires non-empty string `deviceId`',
              }),
        ),
      );
      expect(
        () => LiveViewSubscribe.fromJson({
          'deviceId': 'cam',
          'region': {'x': 0, 'y': 0, 'w': 0, 'h': 4},
        }),
        throwsA(
          isA<LiveViewRequestError>().having(
            (e) => e.code,
            'code',
            LiveViewErrorCode.badRegion,
          ),
        ),
      );
    });

    test('host frames', () {
      expect(
        const LiveViewReady(
          deviceId: 'cam',
          maxDim: 1024,
          maxFps: 2.0,
          jpegQuality: 70,
        ).toJson(),
        {
          'type': 'ready',
          'deviceId': 'cam',
          'maxDim': 1024,
          'maxFps': 2.0,
          'jpegQuality': 70,
        },
      );
      final meta = LiveViewFrameMeta(
        deviceId: 'cam',
        width: 640,
        height: 480,
        frameNumber: 5,
        serverTimestamp: at,
      ).toJson();
      expect(meta, {
        'type': 'frame_meta',
        'deviceId': 'cam',
        'width': 640,
        'height': 480,
        'frameNumber': 5,
        'serverTimestamp': atWord,
      });
      final read = LiveViewFrameMeta.fromJson(meta);
      expect(read.serverTimestamp, at);
      expect(read.frameNumber, 5);
      expect(
        () => LiveViewFrameMeta.fromJson({'deviceId': 'cam', 'width': 0}),
        throwsFormatException,
      );
      expect(
        const LiveViewError(
          code: 'capture_failed',
          deviceId: 'cam',
          message: 'Capture failed on the device.',
        ).toJson(),
        {
          'type': 'error',
          'code': 'capture_failed',
          'deviceId': 'cam',
          'message': 'Capture failed on the device.',
        },
      );
      expect(
        LiveViewError.fromJson({'code': 'decode_failed'}).message,
        'live-view error: decode_failed',
      );
      expect(
        const LiveViewStopped(LiveViewStopReason.serverShutdown).toJson(),
        {'type': 'stopped', 'reason': 'server_shutdown'},
      );
      expect(liveViewPong(at), {'type': 'pong', 'timestamp': atWord});
      expect(LiveViewFrameType.unsubscribe.toJson(), {'type': 'unsubscribe'});
    });

    test('defaults and data channel label', () {
      expect(LiveViewDefaults.maxDim, 1024);
      expect(LiveViewDefaults.maxFps, 2.0);
      expect(LiveViewDefaults.jpegQuality, 70);
      expect(liveViewDataChannelLabel, 'live-view-frames');
    });
  });

  test('session ownership event types', () {
    expect(SessionOwnershipEvent.values.map((e) => e.eventType), [
      'OwnershipClaimed',
      'OwnershipTakenOver',
      'OwnershipReleased',
      'OwnershipAutoReleased',
    ]);
  });
}
