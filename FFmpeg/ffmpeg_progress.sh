# 给 FFmpeg 脚本用的进度条。由各工具 source。
# 用法：
#   ffmpeg_run 时长秒 标签 ffmpeg -i in.mp4 out.mp4
# 时长 <= 0 时只显示已处理时间。

ffmpeg_progress_dir() {
    cd "$(dirname "${BASH_SOURCE[0]}")" && pwd
}

ffmpeg_have_ffprobe() {
    command -v ffprobe >/dev/null 2>&1
}

ffmpeg_parse_time() {
    local raw="${1:-0}"
    awk -v t="$raw" 'BEGIN {
        n = split(t, a, ":")
        if (n == 1) { print a[1] + 0; exit }
        if (n == 2) { print a[1] * 60 + a[2]; exit }
        print a[1] * 3600 + a[2] * 60 + a[3]
    }'
}

ffmpeg_fmt_clock() {
    awk -v s="${1:-0}" 'BEGIN {
        if (s < 0) s = 0
        h = int(s / 3600)
        m = int((s % 3600) / 60)
        sec = int(s % 60)
        if (h > 0) printf "%d:%02d:%02d", h, m, sec
        else printf "%02d:%02d", m, sec
    }'
}

ffmpeg_duration() {
    local file="$1" d=""
    ffmpeg_have_ffprobe || { printf '0\n'; return 0; }
    d=$(ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 "$file" 2>/dev/null || true)
    if [[ -z "$d" || "$d" == "N/A" ]]; then
        d=$(ffprobe -v error -select_streams v:0 -show_entries stream=duration -of default=noprint_wrappers=1:nokey=1 "$file" 2>/dev/null || true)
    fi
    if [[ -z "$d" || "$d" == "N/A" ]]; then
        printf '0\n'
    else
        printf '%s\n' "$d"
    fi
}

ffmpeg_sum_durations() {
    local total=0 f d
    for f in "$@"; do
        [[ -f "$f" ]] || continue
        d=$(ffmpeg_duration "$f")
        total=$(awk -v a="$total" -v b="$d" 'BEGIN { printf "%.3f", a + b }')
    done
    printf '%s\n' "$total"
}

ffmpeg_read_progress_us() {
    local file="$1"
    [[ -f "$file" ]] || { printf '0 0\n'; return 0; }
    awk '
        /^out_time_us=/ { us = substr($0, index($0, "=") + 1) }
        /^out_time_ms=/ { if (us == "") us = substr($0, index($0, "=") + 1) }
        /^progress=/ { st = substr($0, index($0, "=") + 1) }
        END {
            if (us == "") us = 0
            end = (st == "end") ? 1 : 0
            printf "%d %d\n", us + 0, end
        }
    ' "$file"
}

ffmpeg_draw_bar() {
    local pct="$1" now="$2" total="$3" label="$4"
    local width=28 filled empty bar
    if [[ "$pct" -lt 0 ]]; then pct=0; fi
    if [[ "$pct" -gt 100 ]]; then pct=100; fi
    filled=$((pct * width / 100))
    empty=$((width - filled))
    bar=$(printf '%*s' "$filled" '' | tr ' ' '=')
    if [[ "$filled" -gt 0 && "$pct" -lt 100 ]]; then
        bar="${bar%=}>"
    fi
    bar+=$(printf '%*s' "$empty" '' | tr ' ' ' ')
    if awk -v t="$total" 'BEGIN { exit !(t + 0 > 0) }'; then
        printf '\r%s [%s] %3d%%  %s / %s' "$label" "$bar" "$pct" "$(ffmpeg_fmt_clock "$now")" "$(ffmpeg_fmt_clock "$total")"
    else
        printf '\r%s [%s]  %s' "$label" "$bar" "$(ffmpeg_fmt_clock "$now")"
    fi
}

# 运行 ffmpeg 并画进度条。第一个参数是预计时长（秒），第二个是标签，后面是完整命令。
ffmpeg_run() {
    local duration="$1" label="$2"
    shift 2
    local prog err pid rc=0 us end pct now
    local -a cmd=("$@")

    if [[ "${cmd[0]:-}" != "ffmpeg" ]]; then
        cmd=(ffmpeg "${cmd[@]}")
    fi

    prog=$(mktemp)
    err=$(mktemp)
    : >"$prog"

    # 进度参数必须放在输出文件前面。
    cmd=(ffmpeg -nostdin -hide_banner -nostats -progress "$prog" "${cmd[@]:1}")
    local out="${cmd[-1]}"
    local has_overwrite=0 arg
    for arg in "${cmd[@]}"; do
        [[ "$arg" == "-y" || "$arg" == "-n" ]] && has_overwrite=1
    done
    if [[ "$has_overwrite" -eq 0 && -e "$out" ]]; then
        echo "错误：输出已存在：$out" >&2
        rm -f "$prog" "$err"
        return 1
    fi
    "${cmd[@]}" >/dev/null 2>"$err" &
    pid=$!

    trap 'kill "$pid" 2>/dev/null || true' INT TERM

    while kill -0 "$pid" 2>/dev/null; do
        read -r us end < <(ffmpeg_read_progress_us "$prog")
        now=$(awk -v u="$us" 'BEGIN { printf "%.3f", u / 1000000 }')
        if awk -v t="$duration" 'BEGIN { exit !(t + 0 > 0) }'; then
            pct=$(awk -v n="$now" -v t="$duration" 'BEGIN {
                p = int(100 * n / t)
                if (p > 99) p = 99
                if (p < 0) p = 0
                print p
            }')
        else
            pct=0
        fi
        ffmpeg_draw_bar "$pct" "$now" "$duration" "$label"
        sleep 0.2
    done

    wait "$pid" || rc=$?
    trap - INT TERM

    if [[ "$rc" -eq 0 ]]; then
        now="$duration"
        if ! awk -v t="$duration" 'BEGIN { exit !(t + 0 > 0) }'; then
            read -r us end < <(ffmpeg_read_progress_us "$prog")
            now=$(awk -v u="$us" 'BEGIN { printf "%.3f", u / 1000000 }')
        fi
        ffmpeg_draw_bar 100 "$now" "$duration" "$label"
        printf '\n'
    else
        printf '\n'
        echo "错误：ffmpeg 失败" >&2
        tail -n 20 "$err" >&2 || true
    fi

    rm -f "$prog" "$err"
    return "$rc"
}
