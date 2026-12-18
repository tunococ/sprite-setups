#!/usr/bin/env bash
set -euo pipefail

PORT="${1:-28669}"
SERVICE_NAME="${2:-code}"

if ! [[ "$PORT" =~ ^[0-9]+$ ]] || (( PORT < 1024 || PORT > 65535 )); then
  echo "Error: Please provide an unprivileged port between 1024 and 65535." >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "Error: 'jq' is required to parse 'sprite-env' output." >&2
  exit 1
fi

is_vscode_cli() {
  [[ -n "$1" && -x "$1" ]] || return 1
  local help_output
  help_output="$("$1" serve-web --help 2>/dev/null || true)"
  [[ "$help_output" == *"--without-connection-token"* ]]
}

echo "==> Checking Microsoft VS Code CLI installation..."
CODE_BIN="$(command -v code 2>/dev/null || true)"
if ! is_vscode_cli "$CODE_BIN"; then
  CODE_BIN="/usr/local/bin/code"
fi

if is_vscode_cli "$CODE_BIN"; then
  echo "VS Code CLI is already installed ($("$CODE_BIN" --version | head -n 1))."
else
  echo "==> Installing Microsoft VS Code CLI..."
  ARCH="$(uname -m)"
  case "$ARCH" in
  x86_64) CLI_TARGET="cli-alpine-x64" ;;
  aarch64 | arm64) CLI_TARGET="cli-alpine-arm64" ;;
  *)
    echo "Error: Unsupported architecture: $ARCH" >&2
    exit 1
    ;;
  esac

  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  curl -fsSL "https://code.visualstudio.com/sha/download?build=stable&os=${CLI_TARGET}" \
    -o "${TMP_DIR}/vscode_cli.tar.gz"
  tar -xzf "${TMP_DIR}/vscode_cli.tar.gz" -C "${TMP_DIR}"
  sudo install -m 0755 "${TMP_DIR}/code" /usr/local/bin/code
  rm -rf "$TMP_DIR"
  trap - EXIT
  CODE_BIN="/usr/local/bin/code"
fi

echo "==> Registering '${SERVICE_NAME}' service with sprite-env..."
sprite-env service remove "$SERVICE_NAME" >/dev/null 2>&1 || true
REG_JSON="$(sprite-env services register "$SERVICE_NAME" --port "$PORT" --protocol http -- \
  "$CODE_BIN" serve-web \
  --host 0.0.0.0 \
  --port "$PORT" \
  --without-connection-token \
  --accept-server-license-terms \
  --default-folder "$HOME")"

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
