/// One HTTP route of the remote API, declared once for the host and its
/// clients.
///
/// The host binds a handler to each [ApiEndpoint] and reads everything else
/// (who may call it, how often, how large a body, how long it may run) from
/// the [ApiRoute]. Clients use the same value for the method and the path.
library;

/// The verb of a route. [ws] is a WebSocket upgrade, which arrives as a GET.
enum ApiMethod {
  get('GET'),
  post('POST'),
  put('PUT'),
  delete('DELETE'),
  patch('PATCH'),
  ws('WS');

  const ApiMethod(this.wireName);

  /// The name used in the advertised endpoint list (`GET /api/info`).
  final String wireName;

  /// The HTTP verb a request for this route carries.
  String get httpVerb => this == ws ? 'GET' : wireName;

  bool get mayCarryBody => this == post || this == put || this == patch;
}

/// The JSON type of a request field, as the OpenAPI document names it.
enum ApiFieldType { string, integer, number, boolean }

/// One field a route reads from its query or its JSON body. The handler's
/// reader stays the rule; this is what the OpenAPI document tells a client.
class ApiField {
  const ApiField(
    this.name,
    this.type, {
    this.required = false,
    this.description,
    this.values,
  });

  final String name;
  final ApiFieldType type;
  final bool required;

  /// What the field means, its unit and its default, in a sentence.
  final String? description;

  /// The values a string field accepts, when it is one of a few.
  final List<String>? values;
}

/// What a credential must hold to call a route.
enum ApiScope { public, view, control, admin }

/// The device or feature a fine-grained token is granted access to.
enum ApiResource {
  camera('camera'),
  mount('mount'),
  focuser('focuser'),
  filterWheel('filter-wheel'),
  rotator('rotator'),
  dome('dome'),
  cover('cover'),
  guiding('guiding'),
  safety('safety'),
  switchGear('switch'),
  sequencer('sequencer'),
  framing('framing'),
  calibration('calibration'),
  catalog('catalog'),
  filesystem('filesystem'),
  backup('backup'),
  settings('settings'),
  plugins('plugins'),

  /// Connect and disconnect. The device kind is in the request body, so a
  /// fine-grained token needs this resource to power gear on or off.
  devices('devices'),
  mosaic('mosaic'),
  coimaging('coimaging'),
  constellation('constellation'),
  darkroom('darkroom'),
  system('system'),
  info('info');

  const ApiResource(this.wireName);

  /// The name used in token grant specs and in 403 bodies.
  final String wireName;

  /// Other spellings a token grant spec may use.
  static const Map<String, ApiResource> _aliases = {
    'filterwheel': filterWheel,
    'guider': guiding,
    'weather': safety,
    'files': filesystem,
    'co-imaging': coimaging,
    // `/api/collaboration/*` is held to the `constellation` resource.
    'collaboration': constellation,
  };

  /// The resource a grant spec names, by wire name or alias; null when it
  /// names none.
  static ApiResource? tryParse(String? value) {
    final name = value?.trim().toLowerCase();
    if (name == null) return null;
    for (final resource in values) {
      if (resource.wireName == name) return resource;
    }
    return _aliases[name];
  }
}

/// Per-client request ceiling for one route.
enum ApiRateTier {
  none(null),
  control(60),
  highRisk(12);

  const ApiRateTier(this.maxRequestsPerMinute);

  final int? maxRequestsPerMinute;
}

/// How long the host lets a handler run before it answers 503.
enum ApiTimeout {
  /// A read that answers from state the host already holds.
  read,

  /// A read that builds a file (export, backup, PDF, bundle).
  slowRead,

  /// A command, which may wait for hardware.
  command,

  /// A stream that stays open by design (WebSocket, server-sent events).
  openEnded,
}

/// The per-token bucket a request draws from.
enum ApiBucket {
  read('read'),
  write('write'),
  liveView('live-view'),
  imageDownload('image-download');

  const ApiBucket(this.wireName);

  /// The name used in 429 bodies.
  final String wireName;
}

const int _oneMiB = 1024 * 1024;

/// Request body ceilings for the routes that take more than the default.
abstract final class ApiBodyLimit {
  /// Raw image data posted for stats, stretch, debayer or saving.
  static const int image = 64 * _oneMiB;

  /// A backup, dark library or plugin archive.
  static const int archive = 256 * _oneMiB;

  /// A star catalog.
  static const int catalog = 1024 * _oneMiB;

  /// Catalog positions sent to the host's target scorer for a night ranking.
  static const int scoring = 8 * _oneMiB;

  /// A session's frame metrics sent to the host's grader for review.
  static const int frameReview = 8 * _oneMiB;
}

class ApiRoute {
  const ApiRoute(
    this.method,
    this.path, {
    required this.resource,
    required this.scope,
    required this.timeout,
    required this.bucket,
    this.rate = ApiRateTier.none,
    this.audit,
    this.maxBodyBytes = defaultMaxBodyBytes,
    this.sessionOwner = false,
    this.queryToken = false,
    this.query = const [],
    this.body = const [],
  });

  const ApiRoute.get(
    String path, {
    required ApiResource resource,
    ApiScope scope = ApiScope.view,
    ApiRateTier rate = ApiRateTier.none,
    String? audit,
    ApiTimeout timeout = ApiTimeout.read,
    ApiBucket bucket = ApiBucket.read,
    bool queryToken = false,
    List<ApiField> query = const [],
  }) : this(
         ApiMethod.get,
         path,
         resource: resource,
         scope: scope,
         rate: rate,
         audit: audit,
         timeout: timeout,
         bucket: bucket,
         queryToken: queryToken,
         query: query,
       );

  const ApiRoute.post(
    String path, {
    required ApiResource resource,
    ApiScope scope = ApiScope.control,
    ApiRateTier rate = ApiRateTier.none,
    String? audit,
    int maxBodyBytes = defaultMaxBodyBytes,
    ApiTimeout timeout = ApiTimeout.command,
    ApiBucket bucket = ApiBucket.write,
    bool sessionOwner = false,
    List<ApiField> body = const [],
  }) : this(
         ApiMethod.post,
         path,
         resource: resource,
         scope: scope,
         rate: rate,
         audit: audit,
         maxBodyBytes: maxBodyBytes,
         timeout: timeout,
         bucket: bucket,
         sessionOwner: sessionOwner,
         body: body,
       );

  const ApiRoute.put(
    String path, {
    required ApiResource resource,
    ApiScope scope = ApiScope.control,
    ApiRateTier rate = ApiRateTier.none,
    String? audit,
    int maxBodyBytes = defaultMaxBodyBytes,
    ApiTimeout timeout = ApiTimeout.command,
    ApiBucket bucket = ApiBucket.write,
  }) : this(
         ApiMethod.put,
         path,
         resource: resource,
         scope: scope,
         rate: rate,
         audit: audit,
         maxBodyBytes: maxBodyBytes,
         timeout: timeout,
         bucket: bucket,
       );

  const ApiRoute.delete(
    String path, {
    required ApiResource resource,
    ApiScope scope = ApiScope.control,
    ApiRateTier rate = ApiRateTier.none,
    String? audit,
    ApiTimeout timeout = ApiTimeout.command,
    ApiBucket bucket = ApiBucket.write,
  }) : this(
         ApiMethod.delete,
         path,
         resource: resource,
         scope: scope,
         rate: rate,
         audit: audit,
         timeout: timeout,
         bucket: bucket,
       );

  const ApiRoute.ws(String path, {required ApiResource resource})
    : this(
        ApiMethod.ws,
        path,
        resource: resource,
        scope: ApiScope.view,
        timeout: ApiTimeout.openEnded,
        bucket: ApiBucket.read,
      );

  static const int defaultMaxBodyBytes = _oneMiB;

  final ApiMethod method;

  /// Path template. Parameters use `<name>` or `<name|regex>`.
  final String path;

  final ApiScope scope;
  final ApiResource resource;
  final ApiRateTier rate;

  /// Name written to the audit log before and after the handler runs.
  final String? audit;

  final int maxBodyBytes;
  final ApiTimeout timeout;
  final ApiBucket bucket;

  /// While a client holds the session, only that client may call this route.
  final bool sessionOwner;

  /// The route accepts its token as `?access_token=`, for `EventSource`,
  /// which cannot set headers.
  final bool queryToken;

  /// The query fields the route reads, for the OpenAPI document. Empty for a
  /// route not yet described, not for one that reads none.
  final List<ApiField> query;

  /// The JSON body fields the route reads, as [query].
  final List<ApiField> body;

  /// `METHOD /path`, as listed by `GET /api/info`.
  String get signature => '${method.wireName} $path';

  /// The names of the path parameters, in path order.
  List<String> get paramNames => [
    for (final match in _parameter.allMatches(path)) match.group(1)!,
  ];

  /// The path with each `<name>` replaced by its value from [params],
  /// percent-encoded as one segment.
  String fill(Map<String, Object> params) {
    return path.replaceAllMapped(_parameter, (match) {
      final name = match.group(1)!;
      final value = params[name];
      if (value == null) {
        throw ArgumentError.value(params, 'params', 'no value for <$name>');
      }
      return Uri.encodeComponent(value.toString());
    });
  }

  static final RegExp _parameter = RegExp(r'<([^>|]+)(?:\|[^>]*)?>');

  @override
  String toString() => signature;
}

/// A named route. Each API area is an enum of these, so its `values` is the
/// area's route list in match order.
abstract interface class ApiEndpoint {
  ApiRoute get route;
}
