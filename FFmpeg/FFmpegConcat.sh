#!/bin/bash
# 合并当前文件夹里同一扩展名的全部文件，不进入子目录。
#
# 用法：
#   ./FFmpegConcat.sh          自动识别当前文件夹里成组的视频扩展名
#   ./FFmpegConcat.sh mp4      指定扩展名
#
# 扩展名不区分大小写：mp4 会包含 .mp4 和 .MP4。
# 按文件名自然排序（1、2、10）。已存在的输出文件不会被再次合并进去。
# -c copy 要求这些文件的编码、分辨率、音频采样率一致。
# 当前文件夹里有多种扩展名都各自成组时，会停下来让你指定。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ffmpeg_progress.sh
source "$SCRIPT_DIR/ffmpeg_progress.sh"

VIDEO_EXTS=(mp4 avi mov mkv mts m2ts webm wmv flv mpg mpeg ts 3gp m4v)

if ! command -v ffmpeg >/dev/null 2>&1; then
    echo "错误：未找到 ffmpeg" >&2
    exit 1
fi

normalize_ext() {
    local ext="${1#.}"
    printf '%s\n' "${ext,,}"
}

list_ext_files() {
    local ext="$1"
    find . -maxdepth 1 -type f -iname "*.${ext}" ! -name '.*' ! -iname "Concat.${ext}" -print0 | sort -zV
}

count_ext_files() {
    local ext="$1" count=0
    while IFS= read -r -d '' _; do
        count=$((count + 1))
    done < <(list_ext_files "$ext")
    printf '%s\n' "$count"
}

detect_concat_ext() {
    local ext count
    local -a groups=()
    local -a singles=()
    for ext in "${VIDEO_EXTS[@]}"; do
        count=$(count_ext_files "$ext")
        if [[ "$count" -ge 2 ]]; then
            groups+=("$ext:$count")
        elif [[ "$count" -eq 1 ]]; then
            singles+=("$ext")
        fi
    done
    if [[ "${#groups[@]}" -eq 1 ]]; then
        printf '%s\n' "${groups[0]%%:*}"
        return 0
    fi
    if [[ "${#groups[@]}" -gt 1 ]]; then
        echo "当前文件夹里有多组成组的视频，没法自动决定合并哪一组：" >&2
        for item in "${groups[@]}"; do
            echo "  .${item%%:*}  ${item##*:} 个" >&2
        done
        echo "请指定扩展名，例如：./FFmpegConcat.sh mp4" >&2
        return 1
    fi
    if [[ "${#singles[@]}" -gt 0 ]]; then
        echo "当前文件夹没有至少两个相同扩展名的视频，没法按顺序合并。" >&2
        echo "看到的单个文件扩展名：${singles[*]}" >&2
        echo "请指定扩展名，例如：./FFmpegConcat.sh mp4" >&2
        return 1
    fi
    echo "当前文件夹没有可合并的视频文件。" >&2
    echo "请指定扩展名，例如：./FFmpegConcat.sh mp4" >&2
    return 1
}

if [[ $# -ge 1 ]]; then
    ext=$(normalize_ext "$1")
    if [[ -z "$ext" || "$ext" == */* || "$ext" == *.* ]]; then
        echo "错误：扩展名不合法：$1" >&2
        exit 1
    fi
else
    ext=$(detect_concat_ext)
fi

OUTPUT="Concat.${ext}"

list=$(mktemp)
trap 'rm -f "$list"' EXIT

count=0
files=()
while IFS= read -r -d '' path; do
    base=$(basename "$path")
    full="$PWD/$base"
    escaped=${full//\'/\'\\\'\'}
    printf "file '%s'\n" "$escaped" >> "$list"
    files+=("$full")
    count=$((count + 1))
done < <(list_ext_files "$ext")

if [[ "$count" -eq 0 ]]; then
    echo "当前文件夹没有 .${ext} 文件。" >&2
    exit 1
fi
if [[ "$count" -lt 2 ]]; then
    echo "当前文件夹只有 ${count} 个 .${ext} 文件，至少要两个才能合并。" >&2
    exit 1
fi

echo "将按此顺序合并 ${count} 个 .${ext} 文件到 ${OUTPUT}："
for full in "${files[@]}"; do
    echo "  $(basename "$full")"
done

duration=$(ffmpeg_sum_durations "${files[@]}")
ffmpeg_run "$duration" "合并" ffmpeg -f concat -safe 0 -i "$list" -c copy "$OUTPUT"
