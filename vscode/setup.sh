#!/usr/bin/env bash
set -euo pipefail

VSCODE_PORT=18080
HOME_DIR="${HOME:-/home/sprite}"

echo "==> 1. Installing dependencies (nginx & VS Code CLI)..."
if ! command -v nginx >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1 || ! command -v tar >/dev/null 2>&1; then
  sudo apt-get update -qq
  sudo apt-get install -y -qq nginx curl tar
fi

if ! command -v code >/dev/null 2>&1; then
  echo "Installing VS Code CLI..."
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
echo "    HOME_DIR    : $HOME_DIR"
echo "    CODE_BIN    : $CODE_BIN"
echo "    VSCODE_PORT : $VSCODE_PORT"

echo "==> 2. Configuring /etc/nginx/nginx.conf..."
sudo sed -i 's/^user /# user /' /etc/nginx/nginx.conf

echo "==> 3. Writing /etc/nginx/sites-available/default..."
sudo tee /etc/nginx/sites-available/default >/dev/null <<EOF
map \$http_x_forwarded_host \$public_host {
    default \$http_x_forwarded_host;
    ""      \$host;
}

server {
    listen 8080 default_server;
    absolute_redirect off;
    port_in_redirect off;

    # 1. /code or /code/ (no query args) -> open home directory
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

    # 2. /code:<path> -> redirect to /code/?folder=${HOME_DIR}/<path>
    location ~ ^/code:(?<folder_path>.+)\$ {
        if (\$folder_path ~ ^(?<clean_path>.+)/\$) {
            set \$folder_path \$clean_path;
        }
        return 302 /code/?folder=${HOME_DIR}/\$folder_path;
    }

    # 3. All /code/... traffic (assets & WebSockets) -> VS Code Server
    location /code/ {
        proxy_pass http://127.0.0.1:${VSCODE_PORT}/code/;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$public_host;
        proxy_set_header X-Forwarded-Host \$public_host;
        proxy_set_header X-Forwarded-Proto https;
    }

    # 4. /localhost[:PORT][/subpath] -> local services (defaults to port 80)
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

    location / {
        return 404 "Use /code, /code:<path>, or /localhost:<port>\n";
    }
}
EOF

sudo nginx -t

echo "==> 4. Registering persistent sprite-env services..."
sprite-env services delete vscode-web >/dev/null 2>&1 || true
sprite-env services create vscode-web \
  --cmd "$CODE_BIN" \
  --args "serve-web,--host,127.0.0.1,--port,${VSCODE_PORT},--without-connection-token,--server-base-path,/code"

sprite-env services delete port-router >/dev/null 2>&1 || true
sprite-env services create port-router \
  --cmd /usr/sbin/nginx \
  --args "-g,daemon off;" \
  --http-port 8080

echo "==> 5. Verifying services and routes..."
sleep 2
sprite-env services list

SPRITE_URL="$(sprite-env info | grep -oE 'https://[^"]+' | head -n 1 || true)"

echo ""
echo "Setup complete! (Note: On first visit, VS Code Server may take ~15-30s to finish downloading.)"
if [[ -n "$SPRITE_URL" ]]; then
  echo "  Home VS Code                       : ${SPRITE_URL}/code"
  echo "  VS Code at a path relative to home : ${SPRITE_URL}/code:<PATH>"
  echo "  Local host                         : ${SPRITE_URL}/localhost:<PORT>"
  echo "  Local host at port 80              : ${SPRITE_URL}/localhost"
fi
