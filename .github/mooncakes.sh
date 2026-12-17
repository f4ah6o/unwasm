#!/usr/bin/env bash
set -euo pipefail
: "${MOONCAKES_TOKEN:?Missing MOONCAKES_TOKEN repository secret}"
credentials="$HOME/.moon/credentials.json"
[[ ! -e "$credentials" ]] || { echo 'Refusing to overwrite existing credentials' >&2; exit 1; }
umask 077
trap 'rm -f "$credentials"' EXIT
if jq -e 'type == "object" and (.token | type == "string" and length > 0)' <<<"$MOONCAKES_TOKEN" >/dev/null 2>&1; then
  printf '%s\n' "$MOONCAKES_TOKEN" > "$credentials"
else
  jq -n '{token: env.MOONCAKES_TOKEN}' > "$credentials"
fi
unset MOONCAKES_TOKEN
moon publish "$@"
