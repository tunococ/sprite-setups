#!/usr/bin/env bash
set -euo pipefail

PORT="${1:-28670}"
SERVICE_NAME="${2:-code-server}"
LOCALHOST_PROXY_SERVICE="${LOCALHOST_PROXY_SERVICE:-localhost-proxy}"
CONFIG_DIR="${HOME}/.config/code-server"
CONFIG_FILE="${CONFIG_DIR}/config.yaml"

if ! [[ "$PORT" =~ ^[0-9]+$ ]] || (( PORT < 1024 || PORT > 65535 )); then
  echo "Error: Please provide an unprivileged port between 1024 and 65535." >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "Error: 'jq' is required to parse 'sprite-env' output." >&2
  exit 1
fi

echo "==> Checking code-server installation..."
if ! command -v code-server >/dev/null 2>&1; then
  curl -fsSL https://code-server.dev/install.sh | sh
else
  echo "code-server is already installed ($(code-server --version | head -n 1))."
fi

echo "==> Writing config to ${CONFIG_FILE} (port ${PORT}, auth: none)..."
mkdir -p "$CONFIG_DIR"
cat << EOF > "$CONFIG_FILE"
bind-addr: 0.0.0.0:${PORT}
auth: none
cert: false
EOF

echo "==> Resolving VSCODE_PROXY_URI from '${LOCALHOST_PROXY_SERVICE}' service..."
VSCODE_PROXY_URI="${VSCODE_PROXY_URI:-}"
if [[ -n "$VSCODE_PROXY_URI" ]]; then
  echo "  Using VSCODE_PROXY_URI from environment: ${VSCODE_PROXY_URI}"
else
  PROXY_PUBLIC_URL=""
  if PROXY_JSON="$(sprite-env services get "$LOCALHOST_PROXY_SERVICE" 2>/dev/null)"; then
    PROXY_PUBLIC_URL="$(printf '%s' "$PROXY_JSON" | jq -r --arg svc "$LOCALHOST_PROXY_SERVICE" \
      '.service.public_url // .public_url // .services[$svc].public_url // empty')"
  fi
  if [[ -n "$PROXY_PUBLIC_URL" ]]; then
    VSCODE_PROXY_URI="${PROXY_PUBLIC_URL%/}/${LOCALHOST_PROXY_SERVICE}/{{port}}"
  else
    echo "  WARNING: '${LOCALHOST_PROXY_SERVICE}' service not found; run services/localhost-proxy/setup.sh first." >&2
    echo "           Localhost links will fall back to code-server's built-in /proxy/ path." >&2
  fi
fi

echo "==> Registering '${SERVICE_NAME}' service with sprite-env..."
sprite-env service remove "$SERVICE_NAME" >/dev/null 2>&1 || true
REGISTER_CMD=(sprite-env services register "$SERVICE_NAME" --port "$PORT" --protocol http)
if [[ -n "$VSCODE_PROXY_URI" ]]; then
  REGISTER_CMD+=(--env "VSCODE_PROXY_URI=${VSCODE_PROXY_URI}")
fi
REGISTER_CMD+=(-- code-server --config "$CONFIG_FILE")
REG_JSON="$("${REGISTER_CMD[@]}")"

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
echo "  Proxy URI:    ${VSCODE_PROXY_URI}"
