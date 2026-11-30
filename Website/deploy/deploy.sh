#!/bin/sh
set -eu

PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
export PATH

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)
SERVER=${SERVER:-root@8.163.131.168}
DOMAIN=${DOMAIN:-print-to-pdf.app}
REMOTE_ROOT=${REMOTE_ROOT:-/root/data/print_to_pdf_website}
ARCHIVE=$(mktemp "${TMPDIR:-/tmp}/print-to-pdf-website.XXXXXX")
REMOTE_ARCHIVE=/tmp/print-to-pdf-website.$$.tar.gz
RELEASE=releases/$(date -u +%Y%m%d%H%M%S)-$$

cleanup() {
    rm -f "$ARCHIVE"
}
trap cleanup EXIT HUP INT TERM

python3 "$ROOT/Website/build.py" --site-url "https://$DOMAIN"
tar -czf "$ARCHIVE" -C "$ROOT/Website/dist" .
ssh -o BatchMode=yes "$SERVER" "mkdir -p '$REMOTE_ROOT/$RELEASE' '$REMOTE_ROOT/acme' '$REMOTE_ROOT/releases'"
scp -q "$ARCHIVE" "$SERVER:$REMOTE_ARCHIVE"
ssh -o BatchMode=yes "$SERVER" "set -eu; tar -xzf '$REMOTE_ARCHIVE' -C '$REMOTE_ROOT/$RELEASE'; rm -f '$REMOTE_ARCHIVE'; ln -sfn '$REMOTE_ROOT/$RELEASE' '$REMOTE_ROOT/current.next'; mv -Tf '$REMOTE_ROOT/current.next' '$REMOTE_ROOT/current'; nginx -t; systemctl reload nginx; printf '%s\n' '$RELEASE'"

printf 'Deployed https://%s/ to %s:%s/%s\n' "$DOMAIN" "$SERVER" "$REMOTE_ROOT" "$RELEASE"
