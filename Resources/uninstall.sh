#!/bin/sh
set -eu

PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

PRINTER_NAME="Print_To_PDF"
BACKEND_PATH="/usr/libexec/cups/backend/printtopdf"
ICON_PATH="/Library/Printers/Icons/Print To PDF.icns"

if [ "$(id -u)" -ne 0 ]; then
    echo "Uninstallation requires administrator privileges." >&2
    exit 10
fi

existing=$(lpstat -v "$PRINTER_NAME" 2>/dev/null || true)
if [ -n "$existing" ]; then
    case "$existing" in
        *"printtopdf:"*) lpadmin -x "$PRINTER_NAME" ;;
        *)
            echo "Refusing to remove an unrelated printer named $PRINTER_NAME." >&2
            exit 12
            ;;
    esac
fi

rm -f "$BACKEND_PATH" "$ICON_PATH"
exit 0
