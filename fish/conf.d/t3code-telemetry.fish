# Opt out of T3 Code product usage events (ingest.t3.codes -> PostHog) and
# server-side relay tracing (Axiom). The desktop app reads these from the login
# shell. See https://github.com/pingdotgg/t3code/blob/main/docs/user/telemetry.md
set -gx T3CODE_TELEMETRY_ENABLED false
set -gx T3CODE_OTEL_SDK_DISABLED true
