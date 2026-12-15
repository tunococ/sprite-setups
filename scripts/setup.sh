#!/usr/bin/env bash
set -euo pipefail

TTYD_PORT=28671
VSCODE_PORT=28670
HOME_DIR="${HOME:-/home/sprite}"

if ! command -v nginx >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1 || ! command -v tar >/dev/null 2>&1 || ! command -v ttyd >/dev/null 2>&1; then
  echo "==> Installing packages (nginx & ttyd)..."
  sudo apt-get update -qq
  sudo apt-get install -y -qq nginx curl tar ttyd
fi

echo "==> Setting up ttyd-shell..."
sudo tee /usr/local/bin/ttyd-shell > /dev/null <<'EOF'
#!/usr/bin/env bash
TARGET_REL="${1:-.}"
BASE_DIR="${HOME:-/home/sprite}"

RESOLVED_DIR="$(realpath -m "${BASE_DIR}/${TARGET_REL}")"
case "$RESOLVED_DIR" in
    "$BASE_DIR"|"$BASE_DIR"/*) ;;
    *) RESOLVED_DIR="$BASE_DIR" ;;
esac

if [[ -d "$RESOLVED_DIR" ]]; then
    cd "$RESOLVED_DIR"
else
    cd "$BASE_DIR"
    printf '\033[33mDirectory not found: %s (opened %s)\033[0m\r\n' "$RESOLVED_DIR" "$BASE_DIR"
fi

exec bash -l
EOF
sudo chmod +x /usr/local/bin/ttyd-shell

echo "==> Setting up vite-dev..."
sudo tee /usr/local/bin/vite-dev > /dev/null <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

PORT="5173"

while (( PORT <= 65535 )); do
  if ! ss -H -ltn "sport = :${PORT}" | grep -q .; then
    echo "$PORT"
    break
  fi
  ((PORT++))
done

SPRITE_URL="$(sprite-env info | jq -r '.sprite_url')"

(
  until (echo >"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; do
    sleep 0.1
  done
  sleep 0.3
  printf '\n  ➜  Sprite URL: %s/dev:%s/\n' "$SPRITE_URL" "$PORT" >&2
) &

exec ./node_modules/.bin/vite \
  --host 127.0.0.1 \
  --port "$PORT" \
  --strictPort \
  --base "/dev:$PORT/" \
  "$@"
EOF

if ! command -v code >/dev/null 2>&1; then
  echo "==> Installing VS Code CLI..."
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
  curl -fsSL "https://code.visualstudio.com/sha/download?build=stable&os=${CLI_TARGET}" -o "${TMP_DIR}/vscode_cli.tar.gz"
  tar -xzf "${TMP_DIR}/vscode_cli.tar.gz" -C "${TMP_DIR}"
  sudo install -m 0755 "${TMP_DIR}/code" /usr/local/bin/code
  rm -rf "${TMP_DIR}"
fi

CODE_BIN="$(command -v code)"

echo "==> Configuring nginx..."
sudo sed -i 's/^user /# user /' /etc/nginx/nginx.conf

sudo tee /etc/nginx/sites-available/default >/dev/null <<EOF
map \$http_x_forwarded_host \$public_host {
    default \$http_x_forwarded_host;
    ""      \$host;
}

server {
    listen 8080 default_server;
    absolute_redirect off;
    port_in_redirect off;

    # /localhost[:PORT][/subpath] -> local services (defaults to port 80)
    location ~ ^/localhost(?::(?<target_port>[0-9]+))?(?<subpath>/.*)?\$ {
        set \$port \$target_port;
        if (\$port = "") {
            set \$port "80";
        }

        set \$dest_path \$subpath;
        if (\$dest_path = "") {
            set \$dest_path "/";
        }

        proxy_pass http://127.0.0.1:\$port\$dest_path\$is_args\$args;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }

    # /terminal:<path> -> redirect to /terminal/?arg=<path>
    location ~ ^/terminal:(?<term_path>.+)\$ {
        if (\$term_path ~ ^(?<clean_path>.+)/\$) {
            set \$term_path \$clean_path;
        }
        return 302 /terminal/?arg=\$term_path;
    }

    # All /terminal/... traffic -> ttyd
    location /terminal/ {
        proxy_pass http://127.0.0.1:${TTYD_PORT}/terminal/;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$public_host;
        proxy_set_header X-Forwarded-Host \$public_host;
        proxy_set_header X-Forwarded-Proto https;
    }

    # /code or /code/ (no query args) -> open home directory
    location ~ ^/code/?\$ {
        if (\$args = "") {
            return 302 /code/?folder=${HOME_DIR};
        }
        proxy_pass http://127.0.0.1:${VSCODE_PORT};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$public_host;
        proxy_set_header X-Forwarded-Host \$public_host;
        proxy_set_header X-Forwarded-Proto https;
    }

    # /code:<path> -> redirect to /code/?folder=${HOME_DIR}/<path>
    location ~ ^/code:(?<folder_path>.+)\$ {
        if (\$folder_path ~ ^(?<clean_path>.+)/\$) {
            set \$folder_path \$clean_path;
        }
        return 302 /code/?folder=${HOME_DIR}/\$folder_path;
    }

    # All /code/... traffic (assets & WebSockets) -> VS Code Server
    location /code/ {
        proxy_pass http://127.0.0.1:${VSCODE_PORT}/code/;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$public_host;
        proxy_set_header X-Forwarded-Host \$public_host;
        proxy_set_header X-Forwarded-Proto https;
    }

    # /dev:<port>/ -> point to localhost:<port>/dev:<port>/
    # Note that <port> appears twice in the local URL because the development
    # server of frameworks like Vite need the path to be the same in the
    # global URL and in the local URL.
    #
    # One other difference between /dev and /localhost is that /dev will put
    # Host as 127.0.0.1 in the header.
    location ~ ^/dev(?::(?<target_port>[0-9]+))?(?<subpath>/.*)?$ {
        set \$port \$target_port;
        if (\$port = "") {
            set \$port "80";
        }

        set \$dest_path \$subpath;
        if (\$dest_path = "") {
            set \$dest_path "/";
        }

        proxy_pass http://127.0.0.1:\$port/dev:\$port\$dest_path\$is_args\$args;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host 127.0.0.1;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }

    location / {
        return 404 "Use /code, /code:<path>, or /localhost:<port>\n";
    }
}
EOF

sudo nginx -t
sudo nginx -s reload

echo "==> Registering persistent sprite-env services..."
sprite-env services delete port-router >/dev/null 2>&1 || true
sprite-env services create port-router \
  --cmd /usr/sbin/nginx \
  --args "-g,daemon off;" \
  --http-port 8080

sprite-env services delete vscode-web >/dev/null 2>&1 || true
sprite-env services create vscode-web \
  --cmd "$CODE_BIN" \
  --args "serve-web,--host,127.0.0.1,--port,${VSCODE_PORT},--without-connection-token,--server-base-path,/code"

sprite-env services delete web-terminal >/dev/null 2>&1 || true
sprite-env services create web-terminal \
  --cmd "$(command -v ttyd)" \
  --args "--interface,127.0.0.1,--port,${TTYD_PORT},--base-path,/terminal,--writable,--url-arg,/usr/local/bin/ttyd-shell"

SPRITE_URL="$(sprite-env info | jq -r '.sprite_url')"

LOCALHOST_URL="${SPRITE_URL}/localhost"
DEV_URL="${SPRITE_URL}/dev"
TTYD_URL="${SPRITE_URL}/terminal"
VSCODE_URL="${SPRITE_URL}/code"

sudo tee "${HOME_DIR}/service-paths.txt" >/dev/null <<EOF
localhost: ${LOCALHOST_URL}
dev: ${DEV_URL}
ttyd: ${TTYD_URL}
vscode: ${VSCODE_URL}
localhost with port: ${LOCALHOST_URL}:12345
dev server with port: ${DEV_URL}:12345
ttyd with directory: ${TTYD_URL}:mydir
vscode with directory: ${VSCODE_URL}:mydir
EOF

echo ""
echo "==> Setup complete! Check ${HOME_DIR}/service-paths.txt for a list of service URLs."
echo ""
cat "${HOME_DIR}/service-paths.txt"
echo ""
echo ""

