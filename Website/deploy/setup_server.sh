#!/bin/sh
set -eu

PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
export PATH

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SERVER=${SERVER:-root@8.163.131.168}
DOMAIN=${DOMAIN:-print-to-pdf.app}
REMOTE_ROOT=${REMOTE_ROOT:-/root/data/print_to_pdf_website}
ACME_HOME=${ACME_HOME:-/root/.acme.sh}
NGINX_CONFIG=/etc/nginx/conf.d/$DOMAIN.conf
SSL_DIR=/etc/nginx/ssl/$DOMAIN

if ! ssh -o BatchMode=yes "$SERVER" 'command -v nginx >/dev/null && command -v curl >/dev/null'; then
    printf 'Server requires nginx and curl.\n' >&2
    exit 1
fi

if ! ssh -o BatchMode=yes "$SERVER" "test -x '$ACME_HOME/acme.sh'"; then
    if [ -z "${ACME_EMAIL:-}" ]; then
        printf 'Set ACME_EMAIL to install acme.sh on a new server.\n' >&2
        exit 1
    fi
    ssh -o BatchMode=yes "$SERVER" "curl -fsSL https://get.acme.sh | sh -s -- email='$ACME_EMAIL'"
fi

ssh -o BatchMode=yes "$SERVER" "mkdir -p '$REMOTE_ROOT/deploy' '$REMOTE_ROOT/acme' '$REMOTE_ROOT/releases' '$SSL_DIR'"
scp -q "$SCRIPT_DIR/nginx.bootstrap.conf" "$SCRIPT_DIR/nginx.conf" "$SERVER:$REMOTE_ROOT/deploy/"
ssh -o BatchMode=yes "$SERVER" "cp '$REMOTE_ROOT/deploy/nginx.bootstrap.conf' '$NGINX_CONFIG' && nginx -t && systemctl reload nginx"
ssh -o BatchMode=yes "$SERVER" "'$ACME_HOME/acme.sh' --issue --server letsencrypt --alpn -d '$DOMAIN' -d 'www.$DOMAIN' --keylength ec-256 --pre-hook 'systemctl stop nginx' --post-hook 'systemctl start nginx'"
ssh -o BatchMode=yes "$SERVER" "'$ACME_HOME/acme.sh' --install-cert -d '$DOMAIN' --ecc --fullchain-file '$SSL_DIR/fullchain.pem' --key-file '$SSL_DIR/key.pem' --reloadcmd 'nginx -t && systemctl reload nginx'"
ssh -o BatchMode=yes "$SERVER" "cp '$REMOTE_ROOT/deploy/nginx.conf' '$NGINX_CONFIG'; if ! nginx -t; then cp '$REMOTE_ROOT/deploy/nginx.bootstrap.conf' '$NGINX_CONFIG'; nginx -t; systemctl reload nginx; exit 1; fi; systemctl reload nginx"

printf 'HTTPS is configured for %s. Deploy the website with Website/deploy/deploy.sh.\n' "$DOMAIN"
