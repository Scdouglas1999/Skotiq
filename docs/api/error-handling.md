# Error Handling Reference

Complete guide to error handling in the Skotiq API.

## SkotiqError

Every native call fails with one type, `SkotiqError` from `package:skotiq_bridge`:

```dart
class SkotiqError implements FrbException {
  final ErrorKind kind;     // what went wrong
  final String message;     // the driver's or the operation's words
  final String? deviceId;   // the device the failure is about, when one
  final bool retryable;     // trying again unchanged can work
}
```

`ErrorKind` is one enum: `deviceNotFound`, `connectionFailed`, `notConnected`,
`disconnected`, `hardware`, `timeout`, `invalidParameter`, `invalidInput`,
`invalidDeviceId`, `operationFailed`, `notSupported`, `busy`, `invalidState`,
`runStillPaused`, `image`, `noImageAvailable`, `exposureCancelled`,
`exposureFailed`, `io`, `serialization`, `internal`, `cancelled`,
`runtimeInitFailed`, the guiding and sequencer refusals (`noLockPosition`,
`noStarSelected`, `noGuideStarFound`, `executorNotIdle`, `noSequenceLoaded`,
`runHeldByAction`), the DepthLock refusals (`depthLockNoSuchGoal`,
`depthLockStaleRevision`, `depthLockUnavailable`), `lightLeak` and the live-stack
refusals (`liveStackMisaligned`, `liveStackOtherFilter`, `liveStackUnreadable`,
`liveStackTooFewReferenceStars`).

Read the kind, never the words:

```dart
try {
  await bridge.apiConnectDevice(deviceType: type, deviceId: id);
} on bridge.SkotiqError catch (e) {
  switch (e.kind) {
    case bridge.ErrorKind.notConnected:
      // ...
    case bridge.ErrorKind.timeout:
      // ...
    default:
      // ...
  }
}
```

`skotiq_core` turns it into the app's error and sentence in one place,
`bridgeErrorMessage` (`lib/src/errors/bridge_error_message.dart`); the host
answers each kind with its own HTTP status (`validation.dart`).

The JSON entry points (post-session, Darkroom, sky atlas, difference image,
mosaic) fail with the same type: `invalidInput` for a request that does not
decode, `operationFailed` for the work's own failure, `serialization` for a
reply that does not encode. Their Dart seams call them through
`bridgeJsonReply`, which throws the words alone.

## Error Messages

`message` holds the driver's or the operation's words; it is empty for the
kinds that need none (`noImageAvailable`, `exposureCancelled`, `cancelled`).
`toString()` is `SkotiqError(kind): message`, for logs only.

## Error Events

Errors may also be emitted through the event stream:

```dart
backend.eventStream.listen((event) {
  if (event.severity == EventSeverity.error) {
    print('Error event: ${event.eventType}');
    print('Details: ${event.data}');
  }
});
```

## Best Practices

1. **Always handle errors** - Don't let errors propagate unhandled
2. **Provide user feedback** - Show meaningful error messages to users
3. **Log errors** - Log errors for debugging
4. **Retry logic** - Consider retrying transient errors (timeouts, connection failures)
5. **Graceful degradation** - Handle errors gracefully without crashing

## Example: Comprehensive Error Handling

```dart
Future<bool> connectCamera(String deviceId) async {
  try {
    await bridge.apiConnectDevice(deviceType: DeviceType.camera, deviceId: deviceId);
    return true;
  } on bridge.SkotiqError catch (e) {
    switch (e.kind) {
      case bridge.ErrorKind.deviceNotFound:
        showError('Camera not found: ${e.message}');
      case bridge.ErrorKind.connectionFailed:
        // e.retryable says whether trying again can work.
        showError('Connection failed: ${e.message}');
      default:
        logger.error('Unexpected error connecting camera', error: e);
        showError(e.message);
    }
    return false;
  }
}
```
