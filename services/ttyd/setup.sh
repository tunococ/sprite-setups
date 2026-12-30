#!/usr/bin/env bash
set -euo pipefail

PORT="${1:-28671}"
SERVICE_NAME="${2:-ttyd}"
LOCALHOST_PROXY_SERVICE="${LOCALHOST_PROXY_SERVICE:-localhost-proxy}"
APP_DIR="${HOME}/.config/ttyd"
INDEX_FILE="${APP_DIR}/index.html"
RAW_BASE_URL="${RAW_BASE_URL:-https://raw.githubusercontent.com/tunococ/sprite-setups/refs/heads/main/services/ttyd}"

if ! [[ "$PORT" =~ ^[0-9]+$ ]] || (( PORT < 1024 || PORT > 65535 )); then
  echo "Error: Please provide an unprivileged port between 1024 and 65535." >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "Error: 'jq' is required to parse 'sprite-env' output." >&2
  exit 1
fi

if ! command -v node >/dev/null 2>&1; then
  echo "Error: 'node' is required to build the custom index.html." >&2
  exit 1
fi

echo "==> Checking ttyd installation..."
if command -v ttyd >/dev/null 2>&1; then
  echo "ttyd is already installed ($(ttyd --version | head -n 1))."
else
  echo "==> Installing ttyd..."
  sudo apt-get update -y
  sudo apt-get install -y ttyd
fi

echo "==> Resolving localhost-proxy URL from '${LOCALHOST_PROXY_SERVICE}' service..."
LOCALHOST_PROXY_URL="${LOCALHOST_PROXY_URL:-}"
if [[ -n "$LOCALHOST_PROXY_URL" ]]; then
  echo "  Using LOCALHOST_PROXY_URL from environment: ${LOCALHOST_PROXY_URL}"
else
  PROXY_PUBLIC_URL=""
  if PROXY_JSON="$(sprite-env services get "$LOCALHOST_PROXY_SERVICE" 2>/dev/null)"; then
    PROXY_PUBLIC_URL="$(printf '%s' "$PROXY_JSON" | jq -r --arg svc "$LOCALHOST_PROXY_SERVICE" \
      '.service.public_url // .public_url // .services[$svc].public_url // empty')"
  fi
  if [[ -n "$PROXY_PUBLIC_URL" ]]; then
    LOCALHOST_PROXY_URL="${PROXY_PUBLIC_URL%/}/${LOCALHOST_PROXY_SERVICE}"
  else
    echo "  WARNING: '${LOCALHOST_PROXY_SERVICE}' service not found; run services/localhost-proxy/setup.sh first." >&2
    echo "           Localhost links will not be rewritten (ttyd will still run)." >&2
  fi
fi

echo "==> Building custom index.html at ${INDEX_FILE}..."
mkdir -p "$APP_DIR"
curl -fsSL "${RAW_BASE_URL}/localhost-links.js" -o "${APP_DIR}/localhost-links.js"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# The Debian ttyd package auto-starts a service on 127.0.0.1:7681 after
# `apt-get install`; fetch the exact HTML served by this binary so the injected
# script always matches the installed version.
curl -fsS --compressed --retry 5 --retry-connrefused --retry-delay 1 \
  "http://127.0.0.1:7681/" -o "$TMP_DIR/index.html"

LOCALHOST_PROXY_URL="$LOCALHOST_PROXY_URL" \
LOCALHOST_PROXY_SERVICE="$LOCALHOST_PROXY_SERVICE" \
node - "$TMP_DIR/index.html" "$APP_DIR/localhost-links.js" > "$INDEX_FILE" <<'NODE'
const fs = require('fs');
const html = fs.readFileSync(process.argv[2]);
const js = fs.readFileSync(process.argv[3]);
const idx = html.indexOf('</body>');
if (idx < 0) {
  console.error('[ttyd] fetched page is missing </body>');
  process.exit(1);
}
const base = process.env.LOCALHOST_PROXY_URL || '';
const svc = process.env.LOCALHOST_PROXY_SERVICE || 'localhost-proxy';
const config = Buffer.from(
  '<script>window.__LOCALHOST_PROXY_BASE__=' + JSON.stringify(base) + ';' +
  'window.__LOCALHOST_PROXY_SERVICE__=' + JSON.stringify(svc) + ';</script>',
  'utf8'
);
process.stdout.write(Buffer.concat([
  html.slice(0, idx),
  config,
  Buffer.from('<script>'),
  js,
  Buffer.from('</script>'),
  html.slice(idx),
]));
NODE

echo "==> Registering '${SERVICE_NAME}' service with sprite-env..."
sprite-env service remove "$SERVICE_NAME" >/dev/null 2>&1 || true
REG_JSON="$(sprite-env services register "$SERVICE_NAME" --port "$PORT" --protocol http -- \
  ttyd --port "$PORT" --writable --cwd "$HOME" --index "$INDEX_FILE" bash)"

# 1. Primary: read URLs directly from the register command's return value
PUBLIC_URL="$(printf '%s' "$REG_JSON" | jq -r --arg svc "$SERVICE_NAME" '(.public_url // .services[$svc].public_url // .[$svc].public_url) // empty')"
INTERNAL_URL="$(printf '%s' "$REG_JSON" | jq -r --arg svc "$SERVICE_NAME" '(.internal_url // .services[$svc].internal_url // .[$svc].internal_url) // empty')"

# 2. Fallback: construct URLs from sprite-env info + existing service org slug if missing
if [[ -z "$PUBLIC_URL" || -z "$INTERNAL_URL" ]]; then
  INFO_JSON="$(sprite-env info 2>/dev/null || echo '{}')"
  SPRITE_NAME="$(printf '%s' "$INFO_JSON" | jq -r '.name // empty')"
  CLUSTER_ID="$(printf '%s' "$INFO_JSON" | jq -r '.cluster_id // "default"')"

  if [[ -z "$PUBLIC_URL" ]]; then
    ORG_SLUG="$(printf '%s' "$INFO_JSON" | jq -r '
      (.services | to_entries | map(.value.public_url) | map(select(. != null)) | first) // ""
      | sub("\\.sprites\\.app$"; "")
      | split("--") | last // empty
    ')"
    if [[ -n "$SPRITE_NAME" && -n "$ORG_SLUG" ]]; then
      PUBLIC_URL="https://${SERVICE_NAME}--${SPRITE_NAME}--${CLUSTER_ID}--${ORG_SLUG}.sprites.app"
    fi
  fi

  if [[ -z "$INTERNAL_URL" && -n "$SPRITE_NAME" ]]; then
    INTERNAL_URL="http://${SERVICE_NAME}--${SPRITE_NAME}--${CLUSTER_ID}.sprite.internal"
  fi
fi

echo "==> Success! '${SERVICE_NAME}' is registered on port ${PORT}."

[[ -n "$INTERNAL_URL" ]] && echo "  Internal URL: ${INTERNAL_URL}" || echo "  ERROR: Cannot retrieve the internal URL for the service"
[[ -n "$PUBLIC_URL" ]] && echo "  Public URL:   ${PUBLIC_URL}" || echo "  ERROR: Cannot retrieve the public URL for the service"
