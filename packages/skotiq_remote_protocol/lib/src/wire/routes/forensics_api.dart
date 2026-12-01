import '../api_route.dart';

/// The host's records of why the run's grader rejected a frame.
enum ForensicsApi implements ApiEndpoint {
  forCapturedImage(
    ApiRoute.get(
      '/api/forensics/captured-images/<imageId>',
      resource: ApiResource.sequencer,
    ),
  ),
  forSession(
    ApiRoute.get(
      '/api/forensics/sessions/<sessionId>',
      resource: ApiResource.sequencer,
    ),
  );

  const ForensicsApi(this.route);

  @override
  final ApiRoute route;
}
