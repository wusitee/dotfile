# Opt out of T3 Code product usage events (ingest.t3.codes -> PostHog) and
# server-side relay tracing (Axiom). Of these two, the desktop app imports only
# T3CODE_TELEMETRY_ENABLED from the login shell; t3code-guard.sh exports both,
# and the t3 CLI inherits both from this shell.
# See https://github.com/pingdotgg/t3code/blob/main/docs/user/telemetry.md
set -gx T3CODE_TELEMETRY_ENABLED false
set -gx T3CODE_OTEL_SDK_DISABLED true
