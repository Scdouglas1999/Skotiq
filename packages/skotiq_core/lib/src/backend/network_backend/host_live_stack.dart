part of '../network_backend.dart';

/// The live stack a linked imaging host builds from the frames it captures.
class HostLiveStack extends _HostDomain {
  HostLiveStack(super.link);

  Future<RemoteJob> followJob(
    String jobId, {
    required Duration timeout,
    required Duration pollInterval,
    void Function(RemoteJob snapshot)? onUpdate,
  }) => _link.followJob(
    jobId,
    timeout: timeout,
    pollInterval: pollInterval,
    onUpdate: onUpdate,
  );

  /// Have the host write the stack of [filterKey] (the active slot when
  /// null) as a FITS master in its master library. Returns the host's
  /// `{masterId, fileName, stackedFrameCount, totalIntegrationSecs}`.
  Future<Map<String, dynamic>> stackingSaveMaster({String? filterKey}) => _post(
    StackingApi.saveMaster,
    body: LiveStackSaveMasterRequest(
      filterKey: explicitLiveStackFilterKey(filterKey),
    ).toJson(),
    maxAttempts: 1,
  );

  /// Copy the FITS file of the host's master [masterId] to [localPath].
  Future<void> stackingDownloadMaster(int masterId, String localPath) =>
      _downloadToFile(
        StackingApi.masterFile,
        localPath,
        path: {'masterId': masterId},
      );

  /// Add a host-side frame to the stack of [filterKey] (the one that took the
  /// last frame when null) and return the refreshed result (dimensions +
  /// stats + stacked pixels).
  Future<LiveStackingResult> stackingAddFrame(
    String imagePath, {
    String? filterKey,
  }) async {
    await _post(
      StackingApi.addFrame,
      body: LiveStackAddFrameRequest(imagePath, filterKey: filterKey).toJson(),
    );
    return stackingGetResult(filterKey: filterKey);
  }

  /// Have the host add [imagePaths] (host paths, oldest first) to its
  /// running stack as a `stacking.add-frames` job; returns the job id once
  /// the host has taken them on.
  Future<String> stackingAddFrames(List<String> imagePaths) async {
    final response = await _post(
      StackingApi.addFrames,
      body: LiveStackFramesRequest(imagePaths: imagePaths).toJson(),
      maxAttempts: 1,
    );
    return requiredString(response, 'jobId', 'POST /api/stacking/frames');
  }

  /// Fetch the current stacked result: dimensions + stats (JSON) plus the raw
  /// little-endian u16 pixel buffer (binary).
  ///
  /// Every field is required and validated: `width`/`height` must be positive
  /// integers, `channels` must be 1 or 3, `stats` must be complete, and the
  /// downloaded preview must be exactly `width * height * channels` u16 samples.
  /// A truncated, oversized, odd-length, or dimension-mismatched buffer throws
  /// rather than being displayed as a valid stack.
  Future<LiveStackingResult> stackingGetResult({String? filterKey}) async {
    final key = explicitLiveStackFilterKey(filterKey);
    final path = {if (key != null) 'filterKey': key};
    const metaEndpoint = 'GET /api/stacking/result';
    const previewEndpoint = 'GET /api/stacking/preview';
    final meta = await _get(
      key == null ? StackingApi.result : StackingApi.resultFilter,
      path: path,
    );
    final stats = _requireStackingStats(meta, metaEndpoint);
    // The host bins the pixels to its default preview size and says the
    // factor; the views scale the preview back onto the reference frame.
    final downloaded = await _downloadBytesWithHeaders(
      key == null ? StackingApi.preview : StackingApi.previewFilter,
      path: path,
    );
    // Framing can change between the metadata and pixel requests. The
    // headers on the pixels describe the rectangle actually downloaded.
    int geometry(String field, String header, {int? fallback}) {
      final word = downloaded.headers['x-stack-$header'];
      if (word == null) {
        return optionalInt(meta, field, metaEndpoint, min: 0) ??
            fallback ??
            (throw FormatException('Missing $field on $metaEndpoint'));
      }
      final value = int.tryParse(word);
      if (value == null || value < 0) {
        throw FormatException('Invalid $header on $previewEndpoint');
      }
      return value;
    }

    final width = geometry('width', 'width');
    final height = geometry('height', 'height');
    final channels = _requireStackingChannels(meta, metaEndpoint);
    final bytes = downloaded.bytes;
    if ((width == 0 || height == 0) &&
        !(width == 0 &&
            height == 0 &&
            bytes.isEmpty &&
            geometry('referenceWidth', 'reference-width', fallback: 0) > 0 &&
            geometry('referenceHeight', 'reference-height', fallback: 0) > 0)) {
      throw const FormatException('Invalid empty stack geometry');
    }
    final samples = width == 0
        ? Uint16List(0)
        : _decodeStackingPreview(
            bytes,
            width,
            height,
            channels,
            previewEndpoint,
          );

    return LiveStackingResult(
      width: width,
      height: height,
      channels: channels,
      originX: geometry('originX', 'origin-x', fallback: 0),
      originY: geometry('originY', 'origin-y', fallback: 0),
      referenceWidth: geometry(
        'referenceWidth',
        'reference-width',
        fallback: width,
      ),
      referenceHeight: geometry(
        'referenceHeight',
        'reference-height',
        fallback: height,
      ),
      revision: geometry('revision', 'revision', fallback: 0),
      data: samples,
      filterKey: key ?? kDefaultLiveStackFilterKey,
      stats: stats,
      binning: _previewBinning(
        downloaded.headers[LiveStackPreviewQuery.binningHeader],
        previewEndpoint,
      ),
    );
  }

  /// The [LiveStackPreviewQuery.binningHeader] factor: 1 from a host that
  /// does not send it, which sends every pixel.
  static int _previewBinning(String? word, String endpoint) {
    if (word == null) return 1;
    final value = int.tryParse(word);
    if (value == null || value < 1) {
      throw FormatException('Invalid binning on $endpoint');
    }
    return value;
  }

  Future<StretchedPreviewFrame> renderColorPreview({
    required String red,
    required String green,
    required String blue,
    String? luminance,
    required int maxDimension,
  }) async {
    final response = await _downloadBytesWithHeaders(
      StackingApi.colorPreview,
      query: {
        'red': red,
        'green': green,
        'blue': blue,
        if (luminance != null) 'luminance': luminance,
        'maxDimension': maxDimension.toString(),
      },
    );
    int header(String name, {int min = 0}) {
      final value = int.tryParse(response.headers['x-stack-$name'] ?? '');
      if (value == null || value < min) {
        throw FormatException('Invalid $name on color stack preview');
      }
      return value;
    }

    final w = header('width', min: 1);
    final h = header('height', min: 1);
    if (w > maxDimension ||
        h > maxDimension ||
        response.headers['x-stack-format'] != 'rgba8' ||
        response.bytes.length != w * h * 4) {
      throw const FormatException('Invalid RGBA color stack preview');
    }
    return StretchedPreviewFrame(
      width: w,
      height: h,
      channels: 3,
      rgba: response.bytes,
      originX: header('origin-x'),
      originY: header('origin-y'),
      referenceWidth: header('reference-width', min: 1),
      referenceHeight: header('reference-height', min: 1),
    );
  }

  /// Current accumulation stats only (cheap; no pixels). Requires a complete
  /// stats object; a partial/malformed 200 throws rather than reporting zeros.
  Future<LiveStackingStats> stackingGetStats() async {
    final response = await _get(StackingApi.stats);
    return _requireStackingStats(response, 'GET /api/stacking/stats');
  }

  /// Merge [changes] (wire fields of [LiveStackingConfig], a cleared one as
  /// null) into the host's config from now on: a running stack takes its
  /// runtime-mutable parameters from the next frame, and the next start
  /// takes all of it.
  Future<void> stackingUpdateConfig(Map<String, Object?> changes) async {
    await _post(StackingApi.updateConfig, body: {'config': changes});
  }

  /// Clear the accumulation (host stays armed).
  ///
  /// [filterKey] resets that slot only. Omitting it resets the whole host
  /// stack.
  Future<void> stackingReset({String? filterKey}) async {
    final key = explicitLiveStackFilterKey(filterKey);
    await _post(
      key == null ? StackingApi.reset : StackingApi.resetFilter,
      path: {if (key != null) 'filterKey': key},
      body: const {},
    );
  }

  /// Start (or arm) live stacking on the host. With [referencePath] (a host
  /// path) the stack starts immediately from that frame; without it the host
  /// arms and the next captured frame becomes the reference.
  ///
  /// Both branches return a complete stats object — an armed host reports a
  /// zero-valued (but fully populated) [LiveStackingStats] because nothing has
  /// stacked yet. A missing/malformed `stats` object is a protocol failure and
  /// throws rather than being manufactured as zero.
  Future<LiveStackingStats> stackingStart({
    String? referencePath,
    String? filterKey,
    LiveStackingConfig config = const LiveStackingConfig(),
  }) async {
    final key = explicitLiveStackFilterKey(filterKey);
    final response = await _post(
      key == null ? StackingApi.start : StackingApi.startFilter,
      path: {if (key != null) 'filterKey': key},
      body: {
        'config': config.toWireJson(),
        if (referencePath != null) 'referencePath': referencePath,
      },
    );
    return _requireStackingStats(response, 'POST /api/stacking/start');
  }

  /// Stop the stacker and disarm host auto-feed.
  ///
  /// [filterKey] stops that slot only. Omitting it stops every slot.
  Future<void> stackingStop({String? filterKey}) async {
    final key = explicitLiveStackFilterKey(filterKey);
    await _post(
      key == null ? StackingApi.stop : StackingApi.stopFilter,
      path: {if (key != null) 'filterKey': key},
      body: const {},
    );
  }

  /// Fetch recent durable Stack-and-Share results, newest first.
  Future<List<RemoteStackedResult>> stackingGetSavedResults({
    int limit = 20,
  }) async {
    if (limit < 1 || limit > 100) {
      throw RangeError.range(limit, 1, 100, 'limit');
    }
    const endpoint = 'GET /api/stacking/results';
    final response = await _get(
      StackingApi.savedResults,
      query: {'limit': limit},
    );
    final rawResults = response['results'];
    if (rawResults is! List) {
      throw const FormatException(
        'GET /api/stacking/results response field `results` must be an array',
      );
    }
    final results = <RemoteStackedResult>[];
    for (var index = 0; index < rawResults.length; index++) {
      final raw = rawResults[index];
      if (raw is! Map) {
        throw FormatException(
          '$endpoint response result at index $index must be an object',
        );
      }
      results.add(
        _savedStackResultFromJson(
          Map<String, dynamic>.from(raw),
          '$endpoint result[$index]',
        ),
      );
    }
    return results;
  }

  /// Fetch one durable Stack-and-Share result without exposing host paths.
  Future<RemoteStackedResult> stackingGetSavedResult(int resultId) async {
    if (resultId <= 0) {
      throw ArgumentError.value(resultId, 'resultId', 'must be positive');
    }
    final endpoint = 'GET /api/stacking/results/$resultId';
    final response = await _get(
      StackingApi.savedResult,
      path: {'resultId': resultId},
    );
    final result = _requireStackingObject(response, 'result', endpoint);
    return _savedStackResultFromJson(result, endpoint);
  }

  /// Download the encoded durable preview for [resultId]. Decoding and exact
  /// dimension validation happen in the provider shared by local and remote
  /// result review.
  Future<Uint8List> stackingGetSavedResultPreview(int resultId) async {
    if (resultId <= 0) {
      throw ArgumentError.value(resultId, 'resultId', 'must be positive');
    }
    final endpoint = 'GET /api/stacking/results/$resultId/preview';
    final downloaded = await _downloadBytesWithHeaders(
      StackingApi.savedResultPreview,
      path: {'resultId': resultId},
    );
    final contentType = downloaded.headers['content-type']
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    if (contentType != 'image/png' && contentType != 'image/jpeg') {
      throw FormatException(
        '$endpoint returned unsupported content type `${contentType ?? 'missing'}`',
      );
    }
    if (downloaded.bytes.isEmpty) {
      throw FormatException('$endpoint returned an empty image');
    }
    const maxPreviewBytes = 256 * 1024 * 1024;
    if (downloaded.bytes.lengthInBytes > maxPreviewBytes) {
      throw FormatException(
        '$endpoint returned ${downloaded.bytes.lengthInBytes} bytes; the '
        'maximum supported preview size is $maxPreviewBytes',
      );
    }
    return downloaded.bytes;
  }
}
