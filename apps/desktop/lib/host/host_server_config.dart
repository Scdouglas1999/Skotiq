import 'package:skotiq_remote_protocol/wire.dart'
    show ApiScope, SkotiqHostMode, kDefaultHeadlessPort;

import '../headless_api/auth_policy.dart';
import '../headless_api/handlers/pairing_handlers.dart' show PairingMode;
import '../launch_arguments.dart' show LaunchOption, LaunchVariable, trimToNull;

/// How the remote access server is to be started: the daemon's from its
/// command line and environment, the GUI's from the Remote Access settings and
/// its stored token.
class HostServerConfig {
  const HostServerConfig({
    required this.hostMode,
    this.port = kDefaultHeadlessPort,
    this.bindLocalOnly = true,
    this.authToken,
    this.scopedAuthTokens = const {},
    this.fineGrainedAuthTokens = const {},
    this.requireAuth = false,
    this.allowUnauthenticated = false,
    this.corsAllowedOrigins = const [],
    this.pairingPrintCodes = false,
    this.pairingMode = PairingMode.lanOpen,
    this.tlsEnabled = false,
    this.tlsCertPath,
    this.tlsKeyPath,
    this.showApiCapturesInPreview = false,
    this.relayArgs = const [],
  });

  /// The daemon's server, from [args] and the environment. The environment is
  /// read first (the systemd/docker idiom); flags override or extend it.
  /// Without any credential the server binds to this computer only.
  factory HostServerConfig.fromCommandLine(
    List<String> args, [
    Map<String, String>? environment,
  ]) => _fromCommandLine(args, environment);

  /// The GUI host's server. Turning Remote Access on is the operator opting
  /// in to the LAN; pairing and scoped tokens still gate every write.
  factory HostServerConfig.remoteAccess({
    required int port,
    required String? token,
    required List<String> launchArgs,
  }) => HostServerConfig(
    port: port,
    hostMode: SkotiqHostMode.gui,
    bindLocalOnly: false,
    showApiCapturesInPreview: true,
    authToken: token,
    requireAuth: true,
    relayArgs: launchArgs,
  );

  final int port;
  final SkotiqHostMode hostMode;
  final bool bindLocalOnly;
  final String? authToken;
  final Map<String, ApiScope> scopedAuthTokens;

  /// Per-resource grants ("control camera but not mount"), from
  /// `SKOTIQ_SCOPED_TOKEN` / repeated `--scoped-token=`.
  final Map<String, HeadlessAuthGrant> fineGrainedAuthTokens;
  final bool requireAuth;

  /// Every endpoint is served without a token, even when tokens are
  /// configured or paired (logged as a warning). Off by default: an
  /// unconfigured server serves only the pairing and dashboard bootstrap.
  /// Distinct from [bindLocalOnly], which decides the interface.
  final bool allowUnauthenticated;
  final List<String> corsAllowedOrigins;
  final bool pairingPrintCodes;
  final PairingMode pairingMode;
  final bool tlsEnabled;
  final String? tlsCertPath;
  final String? tlsKeyPath;

  /// A client's captures also appear in this process's image view (GUI).
  final bool showApiCapturesInPreview;

  /// The launch arguments, read for `--relay-url` and
  /// `--relay-allow-insecure-tls` (the environment is read as well).
  final List<String> relayArgs;
}

HostServerConfig _fromCommandLine(
  List<String> args,
  Map<String, String>? environment,
) {
  String? token;
  var requireAuth = false;
  // Serve-open escape hatch (authentication), distinct from the LAN-bind flag
  // below (network exposure). Default off => FAIL CLOSED.
  var allowUnauthenticated = LaunchOption.allowUnauthenticated.environmentFlag(
    environment,
  );
  var allowUnauthenticatedLan = LaunchOption.allowUnauthenticatedLan
      .environmentFlag(environment);
  var port = kDefaultHeadlessPort;
  final scopedTokens = <String, ApiScope>{};
  final fineGrainedTokens = <String, HeadlessAuthGrant>{};
  final corsAllowedOrigins = <String>[];
  var pairingPrintCodes = LaunchOption.pairingPrintCodes.environmentFlag(
    environment,
  );
  // Default to one-tap LAN pairing; operators can tighten to code-required.
  final pairingMode = PairingMode.fromWire(
    LaunchVariable.pairingMode.environmentValue(environment),
  );
  var tlsEnabled = LaunchOption.tls.environmentFlag(environment);
  String? tlsCertPath = trimToNull(
    LaunchOption.tlsCert.environmentValue(environment),
  );
  String? tlsKeyPath = trimToNull(
    LaunchOption.tlsKey.environmentValue(environment),
  );

  token = LaunchOption.authToken.environmentValue(environment);
  _addScopedToken(
    scopedTokens,
    LaunchOption.viewToken.environmentValue(environment),
    ApiScope.view,
  );
  _addScopedToken(
    scopedTokens,
    LaunchOption.controlToken.environmentValue(environment),
    ApiScope.control,
  );
  // Fine-grained tokens: SKOTIQ_SCOPED_TOKEN carries one or more
  // `<token>=<grant-spec>` entries separated by `;`, e.g.
  // `secretA=camera:control,mount:view;secretB=admin`.
  final envScoped = LaunchOption.scopedToken.environmentValue(environment);
  if (envScoped != null && envScoped.trim().isNotEmpty) {
    for (final entry in envScoped.split(';')) {
      _addFineGrainedToken(fineGrainedTokens, entry);
    }
  }
  if (LaunchOption.port.environmentValue(environment) != null) {
    port =
        int.tryParse(LaunchOption.port.environmentValue(environment)!) ??
        kDefaultHeadlessPort;
  }

  // Why env-first: SKOTIQ_CORS_ORIGINS is the systemd/docker idiom; CLI
  // overrides allow operators to extend the list at launch time.
  final envCors = LaunchOption.corsOrigin.environmentValue(environment);
  if (envCors != null && envCors.trim().isNotEmpty) {
    for (final raw in envCors.split(',')) {
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty) {
        corsAllowedOrigins.add(trimmed);
      }
    }
  }

  for (final arg in args) {
    final parsed = LaunchOption.read(arg);
    if (parsed == null) continue;
    final value = parsed.value;
    switch (parsed.option) {
      case LaunchOption.authToken:
        token = value;
      case LaunchOption.requireAuth:
        requireAuth = true;
      case LaunchOption.allowUnauthenticated:
        allowUnauthenticated = true;
      case LaunchOption.allowUnauthenticatedLan:
        allowUnauthenticatedLan = true;
      case LaunchOption.viewToken:
        _addScopedToken(scopedTokens, value!, ApiScope.view);
      case LaunchOption.controlToken:
        _addScopedToken(scopedTokens, value!, ApiScope.control);
      case LaunchOption.scopedToken:
        _addFineGrainedToken(fineGrainedTokens, value!);
      case LaunchOption.port:
        port = int.tryParse(value!) ?? port;
      case LaunchOption.corsOrigin:
        final origin = value!.trim();
        if (origin.isNotEmpty) {
          corsAllowedOrigins.add(origin);
        }
      case LaunchOption.pairingPrintCodes:
        pairingPrintCodes = true;
      case LaunchOption.tls:
        tlsEnabled = true;
      case LaunchOption.tlsCert:
        tlsCertPath = trimToNull(value);
      case LaunchOption.tlsKey:
        tlsKeyPath = trimToNull(value);
      default:
        break;
    }
  }

  if (token != null && token.trim().isEmpty) {
    token = null;
  }

  // Explicit cert/key paths imply TLS even without --tls; otherwise the
  // operator's paths would be silently ignored. Same rule for the env-var
  // equivalents — passing SKOTIQ_TLS_CERT must enable TLS.
  if (tlsCertPath != null || tlsKeyPath != null) {
    tlsEnabled = true;
  }

  final hasAuthentication =
      token != null ||
      requireAuth ||
      scopedTokens.isNotEmpty ||
      fineGrainedTokens.isNotEmpty;
  return HostServerConfig(
    hostMode: SkotiqHostMode.headless,
    authToken: token,
    requireAuth: requireAuth,
    allowUnauthenticated: allowUnauthenticated,
    bindLocalOnly: !hasAuthentication && !allowUnauthenticatedLan,
    port: port,
    scopedAuthTokens: Map.unmodifiable(scopedTokens),
    fineGrainedAuthTokens: Map.unmodifiable(fineGrainedTokens),
    corsAllowedOrigins: List.unmodifiable(corsAllowedOrigins),
    pairingPrintCodes: pairingPrintCodes,
    pairingMode: pairingMode,
    tlsEnabled: tlsEnabled,
    tlsCertPath: tlsCertPath,
    tlsKeyPath: tlsKeyPath,
    relayArgs: args,
  );
}

void _addScopedToken(
  Map<String, ApiScope> scopedTokens,
  String? token,
  ApiScope scope,
) {
  final normalizedToken = token?.trim();
  if (normalizedToken == null || normalizedToken.isEmpty) {
    return;
  }
  scopedTokens[normalizedToken] = scope;
}

/// Parse one `<token>=<grant-spec>` entry and register it. The token is split
/// on the FIRST `=` so a grant spec containing `:` and `,` survives intact
/// (e.g. `secret=camera:control,mount:view`). Malformed entries (no `=`, empty
/// token, or an unparseable spec) are skipped silently — a fail-closed launch
/// is preferable to crashing the daemon on a typo'd env var.
void _addFineGrainedToken(
  Map<String, HeadlessAuthGrant> fineGrainedTokens,
  String entry,
) {
  final trimmed = entry.trim();
  if (trimmed.isEmpty) return;
  final eq = trimmed.indexOf('=');
  if (eq <= 0) return;
  final token = trimmed.substring(0, eq).trim();
  final spec = trimmed.substring(eq + 1).trim();
  if (token.isEmpty || spec.isEmpty) return;
  final grant = HeadlessAuthGrant.parseSpec(spec);
  if (grant == null) return;
  fineGrainedTokens[token] = grant;
}
