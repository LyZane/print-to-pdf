#!/bin/sh
set -eu

PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

PRINTER_NAME="Print_To_PDF"
BACKEND_PATH="/usr/libexec/cups/backend/printtopdf"
ICON_PATH="/Library/Printers/Icons/Print To PDF.icns"
SPOOL_ROOT="/Users/Shared/Print To PDF"
SOURCE_BACKEND=${1:-}
SOURCE_PPD=${2:-}
SOURCE_ICON=${3:-}
PRINTER_LOCATION=${4:-"Save location is configured in the Print To PDF app"}

if [ "$(id -u)" -ne 0 ]; then
    echo "Installation requires administrator privileges." >&2
    exit 10
fi

if [ -z "$SOURCE_BACKEND" ] || [ ! -f "$SOURCE_BACKEND" ]; then
    echo "The bundled printer backend is missing." >&2
    exit 11
fi

if [ -z "$SOURCE_PPD" ] || [ ! -f "$SOURCE_PPD" ]; then
    echo "The bundled PDF printer description is missing." >&2
    exit 13
fi

if [ -z "$SOURCE_ICON" ] || [ ! -f "$SOURCE_ICON" ]; then
    echo "The bundled printer icon is missing." >&2
    exit 15
fi

temporary_ppd=$(mktemp /tmp/printtopdf-ppd-validation.XXXXXX)
trap 'rm -f "$temporary_ppd"' EXIT HUP INT TERM
awk '!/^\*APPrinterIconPath:/' "$SOURCE_PPD" > "$temporary_ppd"
if ! cupstestppd "$temporary_ppd" >/dev/null 2>&1; then
    echo "The bundled PDF printer description is invalid." >&2
    exit 14
fi
rm -f "$temporary_ppd"
trap - EXIT HUP INT TERM

existing=$(lpstat -v "$PRINTER_NAME" 2>/dev/null || true)
if [ -n "$existing" ]; then
    case "$existing" in
        *"printtopdf:"*) ;;
        *)
            echo "Another printer already uses the name $PRINTER_NAME." >&2
            exit 12
            ;;
    esac
fi

mkdir -p "$SPOOL_ROOT" "/Library/Printers/Icons"
chown root:wheel "$SPOOL_ROOT"
chmod 0777 "$SPOOL_ROOT"

temporary_backend="/usr/libexec/cups/backend/.printtopdf-install-$$"
temporary_icon="/Library/Printers/Icons/.printtopdf-icon-install-$$"
trap 'rm -f "$temporary_backend" "$temporary_icon"' EXIT HUP INT TERM
install -o root -g wheel -m 0700 "$SOURCE_BACKEND" "$temporary_backend"
install -o root -g wheel -m 0644 "$SOURCE_ICON" "$temporary_icon"
mv "$temporary_backend" "$BACKEND_PATH"
mv "$temporary_icon" "$ICON_PATH"
trap - EXIT HUP INT TERM

lpadmin -p "$PRINTER_NAME" \
    -D "Print To PDF" \
    -L "$PRINTER_LOCATION" \
    -v "printtopdf:" \
    -P "$SOURCE_PPD" \
    -o printer-is-shared=false \
    -E

cupsaccept "$PRINTER_NAME"
cupsenable "$PRINTER_NAME"
exit 0
