#!/bin/bash
# 合并当前文件夹里的 MTS 文件。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ffmpeg_progress.sh
source "$SCRIPT_DIR/ffmpeg_progress.sh"

concat_file="2.txt"
out_file="ALL.MTS"

files=()
list=$(mktemp)
trap 'rm -f "$list"' EXIT

shopt -s nullglob
for f in *.MTS; do
    [[ -f "$f" ]] || continue
    files+=("$PWD/$f")
    printf "file '%s'\n" "$PWD/$f" >> "$list"
done

if [[ "${#files[@]}" -eq 0 ]]; then
    echo "当前文件夹没有 MTS 文件。" >&2
    exit 1
fi

duration=$(ffmpeg_sum_durations "${files[@]}")
ffmpeg_run "$duration" "合并 MTS" ffmpeg -f concat -safe 0 -i "$list" -c copy "$out_file"
