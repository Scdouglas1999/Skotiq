import 'dart:async';

import 'no_host_backend.dart';
import 'skotiq_backend.dart';
import '../errors/skotiq_exception.dart' show ConnectionException;
import '../models/backend/backend_types.dart';

const _notConnected = ConnectionException(
  message:
      'Not connected to server. Please connect to a Skotiq Headless Server first.',
  userMessage: 'Not connected to a Skotiq Headless Server',
);

/// The backend of an app that is not linked to any host: the default state of
/// the mobile app, so no local logic (like FFI) runs while it should be acting
/// as a thin client. Every operation fails with the same
/// [ConnectionException].
class DisconnectedBackend with NoHostBackend implements SkotiqBackend {
  final _eventController = StreamController<SkotiqEvent>.broadcast();
  final _polarAlignController =
      StreamController<Map<String, dynamic>>.broadcast();

  @override
  Object refusal(String member) => _notConnected;

  @override
  Stream<SkotiqEvent> get eventStream => _eventController.stream;

  @override
  Stream<Map<String, dynamic>> get polarAlignmentEvents =>
      _polarAlignController.stream;

  @override
  void dispose() {
    _eventController.close();
    _polarAlignController.close();
  }
}
