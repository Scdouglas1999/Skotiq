# The request rules of a Skotiq host's REST API, for the shell tools.
#
# Source it, then set HOSTAPI_BASE (http://127.0.0.1:8080) and HOSTAPI_TOKEN.
# A host answers GET /api/info to anyone; that document names the host's
# release. Every other /api/ request names the sender's release in the
# x-skotiq-version header (LinkVersion.header in
# packages/skotiq_remote_protocol/lib/src/link_version.dart) and presents its
# token as the bearer. tools/live_rig/test_hostapi.py pins these words to the
# Dart sources.

HOSTAPI_RELEASE_HEADER=x-skotiq-version
HOSTAPI_INFO_PATH=/api/info

# The host's release, read from /api/info each time.
hostapi_release() {
  curl -s -m 5 "$HOSTAPI_BASE$HOSTAPI_INFO_PATH" | sed -n 's/.*"version" *: *"\([^"]*\)".*/\1/p'
}

# curl with the host's release and the bearer token; the arguments go to curl.
hostapi_curl() {
  curl -H "Authorization: Bearer $HOSTAPI_TOKEN" \
    -H "$HOSTAPI_RELEASE_HEADER: $(hostapi_release)" "$@"
}
