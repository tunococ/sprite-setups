#!/usr/bin/env bash
set -euo pipefail

PORT="${1:-28672}"
SERVICE_NAME="${2:-localhost-proxy}"
EXCLUDED_PORTS="${3:-53,7681}"
APP_DIR="${HOME}/.config/localhost-proxy"
RAW_BASE_URL="https://raw.githubusercontent.com/tunococ/sprite-setups/refs/heads/main/services/localhost-proxy"

if ! [[ "$PORT" =~ ^[0-9]+$ ]] || (( PORT < 1024 || PORT > 65535 )); then
  echo "Error: Please provide an unprivileged port between 1024 and 65535." >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "Error: 'jq' is required to parse 'sprite-env' output." >&2
  exit 1
fi

if ! command -v node >/dev/null 2>&1; then
  echo "Error: 'node' is required to run proxy-manager.mjs." >&2
  exit 1
fi

echo "==> Installing localhost-proxy files to ${APP_DIR}..."
mkdir -p "$APP_DIR"
curl -fsSL "${RAW_BASE_URL}/proxy-manager.mjs" -o "${APP_DIR}/proxy-manager.mjs"
curl -fsSL "${RAW_BASE_URL}/waiting.html" -o "${APP_DIR}/waiting.html"
chmod +x "${APP_DIR}/proxy-manager.mjs"

echo "==> Registering '${SERVICE_NAME}' service with sprite-env..."
sprite-env service remove "$SERVICE_NAME" >/dev/null 2>&1 || true
REG_JSON="$(sprite-env services register "$SERVICE_NAME" --port "$PORT" --protocol http -- \
  env PORT="$PORT" SERVICE_NAME="$SERVICE_NAME" EXCLUDED_PORTS="$EXCLUDED_PORTS" node "${APP_DIR}/proxy-manager.mjs")"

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
