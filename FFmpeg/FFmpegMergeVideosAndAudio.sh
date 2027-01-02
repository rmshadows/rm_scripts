#!/bin/bash
# 用一条音频替换视频原声，音频不够长时循环，成品长度默认等于视频。
#
# 用法：
#   ./FFmpegMergeVideosAndAudio.sh
#       当前文件夹刚好 1 个视频 + 1 个音频时，自动合并，时长跟视频走。
#   ./FFmpegMergeVideosAndAudio.sh 视频 音频 [输出] [时长]
#       文件不唯一时，手动指定。
#
# 时长留空：用 ffprobe 读取视频时长。需要固定长度时再写成 01:30:00 或秒数。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ffmpeg_progress.sh
source "$SCRIPT_DIR/ffmpeg_progress.sh"

VIDEO_EXTS=(mp4 avi mov mkv mts m2ts webm wmv flv mpg mpeg ts 3gp m4v)
AUDIO_EXTS=(mp3 aac wav flac m4a ogg wma opus aiff aif)
OUTPUT="Task.MP4"
VIDEO_DURATION=""

if ! command -v ffmpeg >/dev/null 2>&1 || ! command -v ffprobe >/dev/null 2>&1; then
    echo "错误：需要 ffmpeg 和 ffprobe" >&2
    exit 1
fi

file_ext() {
    local base ext
    base=$(basename "$1")
    ext="${base##*.}"
    if [[ "$base" == "$ext" ]]; then
        printf '\n'
    else
        printf '%s\n' "${ext,,}"
    fi
}

in_list() {
    local want="$1"
    shift
    local item
    for item in "$@"; do
        if [[ "$item" == "$want" ]]; then
            return 0
        fi
    done
    return 1
}

collect_media() {
    local kind="$1"
    local path base ext
    while IFS= read -r -d '' path; do
        base=$(basename "$path")
        if [[ "$base" == "$OUTPUT" || "$base" == .* ]]; then
            continue
        fi
        ext=$(file_ext "$base")
        if [[ "$kind" == video ]] && in_list "$ext" "${VIDEO_EXTS[@]}"; then
            printf '%s\0' "$PWD/$base"
        elif [[ "$kind" == audio ]] && in_list "$ext" "${AUDIO_EXTS[@]}"; then
            printf '%s\0' "$PWD/$base"
        fi
    done < <(find . -maxdepth 1 -type f ! -name '.*' -print0 | sort -zV)
}

print_media() {
    local title="$1"
    shift
    echo "$title" >&2
    if [[ $# -eq 0 ]]; then
        echo "  （没有）" >&2
        return
    fi
    local item
    for item in "$@"; do
        echo "  $(basename "$item")" >&2
    done
}

detect_pair() {
    local -a videos=()
    local -a audios=()
    local path
    while IFS= read -r -d '' path; do
        videos+=("$path")
    done < <(collect_media video)
    while IFS= read -r -d '' path; do
        audios+=("$path")
    done < <(collect_media audio)

    if [[ "${#videos[@]}" -eq 1 && "${#audios[@]}" -eq 1 ]]; then
        VIDEO="${videos[0]}"
        AUDIO="${audios[0]}"
        return 0
    fi

    echo "当前文件夹不是刚好 1 个视频 + 1 个音频，没法自动合并。" >&2
    print_media "视频：" "${videos[@]}"
    print_media "音频：" "${audios[@]}"
    echo "请指定文件，例如：./FFmpegMergeVideosAndAudio.sh 视频.mp4 音频.mp3" >&2
    return 1
}

if [[ $# -ge 2 ]]; then
    VIDEO="$1"
    AUDIO="$2"
    if [[ $# -ge 3 ]]; then
        OUTPUT="$3"
    fi
    if [[ $# -ge 4 ]]; then
        VIDEO_DURATION="$4"
    fi
elif [[ $# -eq 1 ]]; then
    echo "请同时给出视频和音频，或者不带参数让脚本自动识别。" >&2
    echo "例如：./FFmpegMergeVideosAndAudio.sh 视频.mp4 音频.mp3" >&2
    exit 1
else
    detect_pair
fi

if [[ ! -f "$VIDEO" ]]; then
    echo "错误：找不到视频：$VIDEO" >&2
    exit 1
fi
if [[ ! -f "$AUDIO" ]]; then
    echo "错误：找不到音频：$AUDIO" >&2
    exit 1
fi

echo "视频：$(basename "$VIDEO")"
echo "音频：$(basename "$AUDIO")"
echo "输出：$OUTPUT"

if [[ -z "$VIDEO_DURATION" ]]; then
    VIDEO_DURATION=$(ffmpeg_duration "$VIDEO")
    if [[ -z "$VIDEO_DURATION" || "$VIDEO_DURATION" == "0" ]]; then
        echo "错误：读不到视频时长：$VIDEO" >&2
        exit 1
    fi
    echo "视频时长：${VIDEO_DURATION} 秒"
else
    VIDEO_DURATION=$(ffmpeg_parse_time "$VIDEO_DURATION")
fi

ffmpeg_run "$VIDEO_DURATION" "合并音视频" \
    ffmpeg -an -i "$VIDEO" -stream_loop -1 -i "$AUDIO" -c:v copy -t "$VIDEO_DURATION" "$OUTPUT"
