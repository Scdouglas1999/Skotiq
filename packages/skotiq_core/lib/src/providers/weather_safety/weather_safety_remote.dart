// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

part of '../weather_safety_provider.dart';

/// A linked client's copy of the host's safety verdict for
/// [WeatherSafetyNotifier].
///
/// The verdict arrives on the host's `weatherSafety` runtime channel
/// ([applyHostVerdict]). The host is read once when this state is created, so
/// there is a verdict to show before the channel's next value, and the link's
/// health marks the verdict unavailable while the host cannot be heard: a
/// verdict last heard is not known to hold, and a stale "Safe" must not stay
/// on the card. The re-read after a reconnect shows the host's verdict again.
extension _WeatherSafetyRemote on WeatherSafetyNotifier {
  void _followHostVerdict(HostWeather remote, HostLink link) {
    _hostLinkSubscription = link.connectionStateStream.listen(
      (connection) => _followHostLink(link, connection),
    );
    _followHostLink(link, link.connectionState);
    if (!link.isAuthTokenRejected) {
      unawaited(_readHostVerdict(remote, link, unlessHeard: true));
    }
  }

  void _followHostLink(HostLink link, BackendConnectionState connection) {
    if (!mounted) return;
    if (link.isAuthTokenRejected) {
      _markHostVerdictUnavailable(_authRejectedSafetyWarning);
    } else if (connection != BackendConnectionState.connected) {
      _markHostVerdictUnavailable(_hostNotConnectedSafetyWarning);
    }
  }

  /// Reads the host's verdict now. [unlessHeard] leaves it unshown once the
  /// channel has delivered one, which is newer than an answer that was on its
  /// way. A verdict read while the link is down is not shown: the link's
  /// state already says the host cannot be heard.
  Future<void> _readHostVerdict(
    HostWeather remote,
    HostLink link, {
    bool unlessHeard = false,
  }) async {
    try {
      final response = await remote.getSafetyStatus();
      if (!mounted || (unlessHeard && _hostVerdictArrived)) return;
      if (link.connectionState != BackendConnectionState.connected) return;
      state = WeatherSafetyState.fromJson(response);
    } catch (error) {
      if (!mounted || (unlessHeard && _hostVerdictArrived)) return;
      _markHostVerdictUnavailable(
        'Imaging host safety status unavailable: ${userFacingError(error)}',
      );
    }
  }

  /// A linked client's re-evaluation: the host's verdict as it is now.
  Future<void> _rereadHostVerdict() async {
    final remote = _ref.read(linkedHostWeatherProvider);
    final link = _ref.read(linkedHostLinkProvider);
    if (remote == null || link == null) return;
    _followHostLink(link, link.connectionState);
    if (link.isAuthTokenRejected) return;
    await _readHostVerdict(remote, link);
  }

  /// Sends an operator's safety request to the host, whose verdict then
  /// arrives on its channel.
  Future<void> _askHost(
    Future<Object?> Function() request,
    String failure,
  ) async {
    try {
      await request();
    } catch (error) {
      if (!mounted) return;
      state = WeatherSafetyState.initial().copyWith(
        failModeWarning: '$failure: ${userFacingError(error)}',
        lastEvaluation: DateTime.now(),
      );
    }
  }

  void _markHostVerdictUnavailable(String warning) {
    if (state.hostVerdictUnavailable && state.failModeWarning == warning) {
      return;
    }
    state = WeatherSafetyState.initial().copyWith(
      failModeWarning: warning,
      lastEvaluation: DateTime.now(),
      hostVerdictUnavailable: true,
    );
  }
}

const _authRejectedSafetyWarning =
    'Imaging host safety status unavailable: the host rejected this '
    "device's access token";

const _hostNotConnectedSafetyWarning =
    'Imaging host safety status unavailable: the imaging host is not '
    'connected';
