#!/usr/bin/env bash
# OFD 工具已并入 Office/PDF_Tools。这个入口转到新位置。
set -euo pipefail
HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
exec "$HERE/../PDF_Tools/ofd2pdf.sh" "$@"
