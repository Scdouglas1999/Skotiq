import '../api_route.dart';

enum StackingApi implements ApiEndpoint {
  start(ApiRoute.post('/api/stacking/start', resource: ApiResource.system)),
  startFilter(
    ApiRoute.post(
      '/api/stacking/filters/<filterKey>/start',
      resource: ApiResource.system,
    ),
  ),
  addFrame(
    ApiRoute.post('/api/stacking/add-frame', resource: ApiResource.system),
  ),
  addFrames(
    ApiRoute.post('/api/stacking/frames', resource: ApiResource.system),
  ),
  updateConfig(
    ApiRoute.post('/api/stacking/config', resource: ApiResource.system),
  ),
  reset(ApiRoute.post('/api/stacking/reset', resource: ApiResource.system)),
  resetFilter(
    ApiRoute.post(
      '/api/stacking/filters/<filterKey>/reset',
      resource: ApiResource.system,
    ),
  ),
  stop(ApiRoute.post('/api/stacking/stop', resource: ApiResource.system)),
  stopFilter(
    ApiRoute.post(
      '/api/stacking/filters/<filterKey>/stop',
      resource: ApiResource.system,
    ),
  ),
  status(ApiRoute.get('/api/stacking/status', resource: ApiResource.system)),
  stats(ApiRoute.get('/api/stacking/stats', resource: ApiResource.system)),
  result(ApiRoute.get('/api/stacking/result', resource: ApiResource.system)),
  resultFilter(
    ApiRoute.get(
      '/api/stacking/filters/<filterKey>/result',
      resource: ApiResource.system,
    ),
  ),
  preview(ApiRoute.get('/api/stacking/preview', resource: ApiResource.system)),
  colorPreview(
    ApiRoute.get(
      '/api/stacking/color-preview',
      resource: ApiResource.system,
      timeout: ApiTimeout.slowRead,
      bucket: ApiBucket.imageDownload,
    ),
  ),
  previewFilter(
    ApiRoute.get(
      '/api/stacking/filters/<filterKey>/preview',
      resource: ApiResource.system,
    ),
  ),
  saveMaster(
    ApiRoute.post('/api/stacking/masters', resource: ApiResource.system),
  ),
  masterFile(
    ApiRoute.get(
      '/api/stacking/masters/<masterId>/file',
      resource: ApiResource.system,
    ),
  ),
  savedResults(
    ApiRoute.get('/api/stacking/results', resource: ApiResource.system),
  ),
  savedResultPreview(
    ApiRoute.get(
      '/api/stacking/results/<resultId>/preview',
      resource: ApiResource.system,
    ),
  ),
  savedResult(
    ApiRoute.get(
      '/api/stacking/results/<resultId>',
      resource: ApiResource.system,
    ),
  ),
  shareSelection(
    ApiRoute.post(
      '/api/stacking/share/selection',
      resource: ApiResource.system,
    ),
  ),
  shareRun(ApiRoute.post('/api/stacking/share', resource: ApiResource.system));

  const StackingApi(this.route);

  @override
  final ApiRoute route;
}
