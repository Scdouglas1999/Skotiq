// A companion that cannot open its session says which host and why, keeps
// retrying an unreachable host, never retries a rejected token, and is never
// sent into the first-run equipment wizard.

import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_remote_protocol/wire.dart' show LinkVersionMismatch;

import '../harness/in_memory_database.dart';
import 'package:skotiq_core/errors.dart';

class _FailingBackendNotifier extends BackendNotifier {
  _FailingBackendNotifier(super.ref, this.error, {this.tokenRejected = false});

  final Object error;
  final bool tokenRejected;
  int connects = 0;

  @override
  bool get lastConnectTokenRejected => tokenRejected;

  @override
  Future<void> connect(
    String host,
    int port, {
    String? authToken,
    String scheme = 'http',
    String? pinnedFingerprint,
    String? collaborationViewerId,
    String? collaborationDeviceName,
    String? collaborationDisplayName,
  }) async {
    connects++;
    throw error;
  }
}

const _target = RemoteLaunchTarget(
  host: '192.168.1.100',
  port: 8099,
  token: 'wrong',
);

void main() {
  late _FailingBackendNotifier notifier;

  ProviderContainer containerFor(Object error, {bool tokenRejected = false}) {
    return ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        remoteLaunchTargetProvider.overrideWithValue(_target),
        launchRoleProvider.overrideWithValue(LaunchRole.linkedClient),
        backendProvider.overrideWith((ref) {
          notifier = _FailingBackendNotifier(
            ref,
            error,
            tokenRejected: tokenRejected,
          );
          return notifier;
        }),
      ],
    );
  }

  test('an unreachable host is named and retried on its own', () {
    fakeAsync((async) {
      final container = containerFor(
        const SocketException('Connection refused'),
      );
      container.read(remoteLaunchStatusProvider.notifier).connect();
      async.flushMicrotasks();

      final status = container.read(remoteLaunchStatusProvider);
      expect(status.failure, RemoteLaunchFailure.unreachable);
      expect(
        remoteLaunchFailureMessage(_target, status.failure!),
        "Can't reach the imaging host at 192.168.1.100:8099.",
      );
      expect(notifier.connects, 1);

      async.elapse(RemoteLaunchStatusNotifier.autoRetryInterval);
      async.flushMicrotasks();
      expect(notifier.connects, 2);
      container.dispose();
    });
  });

  test('a rejected token is reported as such and not retried', () {
    fakeAsync((async) {
      final container = containerFor(
        StateError('Connection did not complete (state=error).'),
        tokenRejected: true,
      );
      container.read(remoteLaunchStatusProvider.notifier).connect();
      async.flushMicrotasks();

      final status = container.read(remoteLaunchStatusProvider);
      expect(status.failure, RemoteLaunchFailure.tokenRejected);
      expect(
        remoteLaunchFailureMessage(_target, status.failure!),
        'The imaging host at 192.168.1.100:8099 rejected the access token.',
      );
      async.elapse(const Duration(minutes: 5));
      expect(notifier.connects, 1);
      container.dispose();
    });
  });

  test('a host of another release says which side to update and is not '
      'retried', () {
    fakeAsync((async) {
      final container = containerFor(
        HostVersionMismatchError(
          const LinkVersionMismatch(host: '8.2.0', client: '8.2.1'),
        ),
      );
      container.read(remoteLaunchStatusProvider.notifier).connect();
      async.flushMicrotasks();

      final status = container.read(remoteLaunchStatusProvider);
      expect(status.failure, RemoteLaunchFailure.versionMismatch);
      expect(
        remoteLaunchFailureMessage(_target, status.failure!),
        'The imaging host at 192.168.1.100:8099 runs another Skotiq release.',
      );
      expect(
        status.detail,
        'The host runs Skotiq 8.2.0 and this device runs Skotiq 8.2.1. '
        'Update the host to Skotiq 8.2.1, then connect again.',
      );
      async.elapse(const Duration(minutes: 5));
      expect(notifier.connects, 1);
      container.dispose();
    });
  });

  test('a scope refusal on connect is not a rejected token', () {
    // Text that names a 403 says nothing about which 403 it was.
    const refusal = ServerError(
      code: 'insufficient_scope',
      message: 'HTTP 403: POST /api/ws/ticket failed',
      httpStatus: 403,
    );
    expect(
      classifyRemoteLaunchFailure(refusal, tokenRejected: false),
      isNot(RemoteLaunchFailure.tokenRejected),
    );
    expect(
      classifyRemoteLaunchFailure(
        const ServerError(
          code: 'invalid_token',
          message: 'Invalid authentication token',
          httpStatus: 403,
        ),
        tokenRejected: false,
      ),
      RemoteLaunchFailure.tokenRejected,
    );
  });

  test('a failed connect is read by its type and kind, not its words', () {
    RemoteLaunchFailure read(Object error) =>
        classifyRemoteLaunchFailure(error, tokenRejected: false);
    expect(
      read(const SocketException('Connection refused')),
      RemoteLaunchFailure.unreachable,
    );
    expect(
      read(TimeoutException('no answer')),
      RemoteLaunchFailure.unreachable,
    );
    // The backend's own connect that did not complete, whatever it says.
    expect(
      read(
        const SkotiqError(
          category: BackendErrorCategory.connection,
          message: 'The link to the host did not come up',
          isRecoverable: true,
        ),
      ),
      RemoteLaunchFailure.unreachable,
    );
    expect(
      read(
        const SkotiqError(
          category: BackendErrorCategory.timeout,
          message: 'No answer from the host',
          isRecoverable: true,
        ),
      ),
      RemoteLaunchFailure.unreachable,
    );
    expect(
      read(
        const ServerIdentityMismatchError(
          message: 'Server identity mismatch',
          expectedFingerprint: 'aa',
          actualFingerprint: 'bb',
        ),
      ),
      RemoteLaunchFailure.refused,
    );
    expect(
      read(StateError('the request timed out')),
      RemoteLaunchFailure.refused,
    );
  });

  test('a companion launch never runs the equipment onboarding', () async {
    final container = containerFor(const SocketException('refused'));
    addTearDown(container.dispose);
    expect(
      await container.read(shouldRunEquipmentOnboardingProvider.future),
      isFalse,
    );
  });

  test('a host with no profiles still gets onboarding', () async {
    final container = ProviderContainer(
      overrides: [inMemoryDatabaseOverride()],
    );
    addTearDown(container.dispose);
    expect(
      await container.read(shouldRunEquipmentOnboardingProvider.future),
      isTrue,
    );
  });

  test('a different identity at the remembered address gets no token', () {
    fakeAsync((async) {
      var connects = 0;
      final container = ProviderContainer(
        overrides: [
          inMemoryDatabaseOverride(),
          remoteLaunchTargetProvider.overrideWithValue(
            const RemoteLaunchTarget(
              host: '192.168.1.50',
              port: 8099,
              token: 'paired',
              name: 'DESKTOP-OBS01',
              expectedFingerprint: 'dc2f261109b13423',
              remembered: true,
            ),
          ),
          launchRoleProvider.overrideWithValue(LaunchRole.linkedClient),
          remoteLaunchFingerprintCheckProvider.overrideWithValue(
            (_) async => 'ffff000011112222',
          ),
          backendProvider.overrideWith((ref) {
            notifier = _FailingBackendNotifier(ref, StateError('unused'));
            return notifier;
          }),
        ],
      );
      container.read(remoteLaunchStatusProvider.notifier).connect();
      async.flushMicrotasks();
      connects = notifier.connects;

      final status = container.read(remoteLaunchStatusProvider);
      expect(status.failure, RemoteLaunchFailure.hostChanged);
      expect(connects, 0, reason: 'the token must not be sent');
      async.elapse(const Duration(minutes: 5));
      expect(notifier.connects, 0, reason: 'not retried');
      container.dispose();
    });
  });

  test('a remembered rig is named in its messages', () {
    const target = RemoteLaunchTarget(
      host: '192.168.1.50',
      port: 8099,
      name: 'DESKTOP-OBS01',
    );
    expect(
      remoteLaunchFailureMessage(target, RemoteLaunchFailure.unreachable),
      "Can't reach the imaging host at DESKTOP-OBS01 (192.168.1.50:8099).",
    );
  });
}
