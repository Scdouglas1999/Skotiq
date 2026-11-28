import '../api_route.dart';

enum PostSessionApi implements ApiEndpoint {
  getSettings(
    ApiRoute.get('/api/post-session/settings', resource: ApiResource.system),
  ),
  updateSettings(
    ApiRoute.post('/api/post-session/settings', resource: ApiResource.system),
  ),
  integrateSession(
    ApiRoute.post('/api/post-session/integrate', resource: ApiResource.system),
  ),
  drizzleIntegrate(
    ApiRoute.post('/api/post-session/drizzle', resource: ApiResource.system),
  ),
  analyzeNight(
    ApiRoute.post(
      '/api/post-session/analyze-night',
      resource: ApiResource.system,
    ),
  ),
  buildMasterFlat(
    ApiRoute.post(
      '/api/post-session/build-master-flat',
      resource: ApiResource.system,
    ),
  ),
  colorCalibrate(
    ApiRoute.post(
      '/api/post-session/color-calibrate',
      resource: ApiResource.system,
    ),
  ),
  detectStars(
    ApiRoute.post(
      '/api/post-session/detect-stars',
      resource: ApiResource.system,
    ),
  ),
  extractBackground(
    ApiRoute.post(
      '/api/post-session/extract-background',
      resource: ApiResource.system,
    ),
  ),
  masterAccumulate(
    ApiRoute.post(
      '/api/post-session/master-accumulate',
      resource: ApiResource.system,
    ),
  ),

  /// The Night Doctor report of a session; may compute and store one.
  nightReport(
    ApiRoute.get(
      '/api/post-session/night-report/<sessionId>',
      resource: ApiResource.system,
      scope: ApiScope.admin,
      timeout: ApiTimeout.slowRead,
    ),
  ),

  /// The reviewed master, its depth curve and the project growth that a
  /// session's Report tab shows.
  nightReview(
    ApiRoute.get(
      '/api/post-session/night-report/<sessionId>/review',
      resource: ApiResource.system,
      scope: ApiScope.admin,
      timeout: ApiTimeout.slowRead,
    ),
  ),

  /// A master's preview PNG, by the master's id.
  masterPreview(
    ApiRoute.get(
      '/api/post-session/masters/<masterId>/preview',
      resource: ApiResource.system,
      scope: ApiScope.admin,
    ),
  );

  const PostSessionApi(this.route);

  @override
  final ApiRoute route;
}
