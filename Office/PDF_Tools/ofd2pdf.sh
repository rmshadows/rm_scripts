#!/usr/bin/env bash
# ofd2pdf —— 公文 OFD 转 PDF（包装 zc310/ofd 的 ofd-converter）
#
# 用法：
#   ./ofd2pdf.sh                          # 默认：本脚本同目录（含下级）全部 .ofd
#   ./ofd2pdf.sh 公文.ofd
#   ./ofd2pdf.sh a.ofd b.ofd -o 输出目录/
#   ./ofd2pdf.sh ./某目录/                 # 转该目录下全部 .ofd
#   ./ofd2pdf.sh --setup                   # 只下载/检查转换器
#   ./ofd2pdf.sh --help
#
# 转换器查找顺序：本脚本同目录 → PATH → 用户目录 → 自动下载到用户目录。
# 网络不通时见 README：手动下载 zip，解压后把 ofd-converter 放到用户目录或本脚本同目录。
set -euo pipefail

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
BIN_NAME=ofd-converter
LOCAL_BIN="$HERE/$BIN_NAME"
USER_BIN="${XDG_DATA_HOME:-$HOME/.local/share}/PDF_Tools/$BIN_NAME"

# 与 https://github.com/zc310/ofd/releases 对齐；升级时改这里即可
OFD_CONVERTER_VERSION="${OFD_CONVERTER_VERSION:-v0.3.2}"
RELEASES_PAGE="https://github.com/zc310/ofd/releases"
RELEASES_LATEST="$RELEASES_PAGE/latest"
ASSET_BASE="https://github.com/zc310/ofd/releases/download/${OFD_CONVERTER_VERSION}"

die() { echo "$*" >&2; exit 1; }

normalize_proxy() {
	local value=$1
	if [[ "$value" =~ ^[0-9]+$ ]]; then
		printf 'http://127.0.0.1:%s' "$value"
	elif [[ "$value" != *://* ]]; then
		printf 'http://%s' "$value"
	else
		printf '%s' "$value"
	fi
}

have() { command -v "$1" >/dev/null 2>&1; }

usage() {
	cat <<EOF
用法：ofd2pdf.sh [选项] <文件.ofd|目录>…

  ./ofd2pdf.sh                    默认：脚本同目录（递归）全部 .ofd
  ./ofd2pdf.sh 公文.ofd
  ./ofd2pdf.sh a.ofd b.ofd -o 输出目录/
  ./ofd2pdf.sh ./公文包/
  ./ofd2pdf.sh --setup          只确保本目录有 ofd-converter
  ./ofd2pdf.sh --force-download 强制重新下载转换器
  ./ofd2pdf.sh --proxy 10808    指定下载代理
  ./ofd2pdf.sh --help

不带文件/目录参数时，递归转换「本脚本所在目录」下的 .ofd。
默认：PDF 写在源文件同目录、同名换扩展名（公文.ofd → 公文.pdf）。
-o 可指定输出文件（仅一个输入时）或输出目录（多个输入时）。

转换器：优先用「本脚本同目录」的 $BIN_NAME。
缺了会自动从 GitHub 下载（$OFD_CONVERTER_VERSION）。
网络不行：打开 $RELEASES_LATEST
  下载 ofd-converter-linux-amd64.zip（或 arm64），解压后把
  $BIN_NAME 拷到本脚本同目录，再运行本脚本。详见 README.md。
EOF
}

detect_arch() {
	case "$(uname -m)" in
		x86_64|amd64) printf '%s' amd64 ;;
		aarch64|arm64) printf '%s' arm64 ;;
		*) die "不支持的架构：$(uname -m)。请手动下载对应 ofd-converter，见 README。" ;;
	esac
}

manual_hint() {
	local arch
	arch=$(detect_arch)
	cat >&2 <<EOF

网络自动下载失败时，请手动：
  1. 打开 $RELEASES_LATEST
  2. 下载 ofd-converter-linux-${arch}.zip
     （固定版本也可：
      $ASSET_BASE/ofd-converter-linux-${arch}.zip）
  3. 解压得到 $BIN_NAME
  4. 把 $BIN_NAME 拷到：
      $USER_BIN
     或本脚本同目录：
      $HERE/
  5. chmod +x 上述路径
	  6. 再运行：./ofd2pdf.sh

也可以把本脚本拷到已有 $BIN_NAME 的目录里，在同一目录调用。
EOF
}

download_converter() {
	local arch zip_name url tmpdir zip_path extracted
	arch=$(detect_arch)
	zip_name="ofd-converter-linux-${arch}.zip"
	url="${ASSET_BASE}/${zip_name}"
	tmpdir=$(mktemp -d)
	zip_path="$tmpdir/$zip_name"
	trap 'rm -rf "$tmpdir"' RETURN

	echo "下载 $BIN_NAME（$OFD_CONVERTER_VERSION / linux-$arch）…"
	echo "  $url"
	local proxy="${PROXY_OPT:-${https_proxy:-${HTTPS_PROXY:-${http_proxy:-${HTTP_PROXY:-${all_proxy:-${ALL_PROXY:-}}}}}}}"
	if [[ -n "$proxy" ]]; then
		proxy=$(normalize_proxy "$proxy")
	elif (echo >/dev/tcp/127.0.0.1/10808) >/dev/null 2>&1; then
		proxy="http://127.0.0.1:10808"
	fi
	if [[ -n "$proxy" ]]; then
		echo "  代理 $proxy"
	fi
	if have curl; then
		if [[ -n "$proxy" ]]; then
			curl -fL --connect-timeout 20 --retry 2 -x "$proxy" -o "$zip_path" "$url" || {
				manual_hint
				die "下载失败。"
			}
		else
			curl -fL --connect-timeout 20 --retry 2 -o "$zip_path" "$url" || {
				manual_hint
				die "下载失败。"
			}
		fi
	elif have wget; then
		if [[ -n "$proxy" ]]; then
			https_proxy="$proxy" http_proxy="$proxy" wget -O "$zip_path" "$url" || {
				manual_hint
				die "下载失败。"
			}
		else
			wget -O "$zip_path" "$url" || {
				manual_hint
				die "下载失败。"
			}
		fi
	else
		manual_hint
		die "没有 curl/wget，无法自动下载。"
	fi

	have unzip || die "需要 unzip 解压下载包。可先：sudo apt install unzip"
	unzip -q -o "$zip_path" -d "$tmpdir/out"
	extracted=$(find "$tmpdir/out" -type f -name "$BIN_NAME" | head -n 1)
	[[ -n "$extracted" && -f "$extracted" ]] || {
		manual_hint
		die "zip 里没有找到 $BIN_NAME。"
	}
	mkdir -p "$(dirname -- "$USER_BIN")"
	cp -f "$extracted" "$USER_BIN"
	chmod 755 "$USER_BIN"
	echo "已安装：$USER_BIN"
}

resolve_converter() {
	local force=${1:-0}
	if [[ "$force" == 1 ]]; then
		download_converter
		printf '%s' "$LOCAL_BIN"
		return 0
	fi
	if [[ -x "$LOCAL_BIN" ]]; then
		printf '%s' "$LOCAL_BIN"
		return 0
	fi
	if have "$BIN_NAME"; then
		command -v "$BIN_NAME"
		return 0
	fi
	if [[ -x "$USER_BIN" ]]; then
		printf '%s' "$USER_BIN"
		return 0
	fi
	download_converter
	printf '%s' "$USER_BIN"
}

is_ofd() {
	local f=$1 base
	base=$(basename -- "$f")
	[[ "${base,,}" == *.ofd ]]
}

collect_inputs() {
	local arg path
	INPUTS=()
	for arg in "$@"; do
		if [[ -d "$arg" ]]; then
			while IFS= read -r -d '' path; do
				INPUTS+=("$path")
			done < <(find "$arg" -type f -iname '*.ofd' -print0 | sort -z)
		elif [[ -f "$arg" ]]; then
			is_ofd "$arg" || die "不是 .ofd 文件：$arg"
			INPUTS+=("$arg")
		else
			die "找不到：$arg"
		fi
	done
	[[ ${#INPUTS[@]} -gt 0 ]] || die "没有找到 .ofd 文件。"
}

out_path_for() {
	local src=$1 dest_dir=${2:-} base stem
	base=$(basename -- "$src")
	stem=${base%.*}
	if [[ -n "$dest_dir" ]]; then
		printf '%s/%s.pdf' "${dest_dir%/}" "$stem"
	else
		printf '%s/%s.pdf' "$(cd "$(dirname -- "$src")" && pwd)" "$stem"
	fi
}

convert_one() {
	local conv=$1 src=$2 dest=$3
	mkdir -p "$(dirname -- "$dest")"
	echo "转换：$src → $dest"
	"$conv" --pdf-embed-external-fonts "$src" "$dest"
}

main() {
	local force_dl=0 setup_only=0 out_opt="" args=()
	PROXY_OPT=""
	local conv dest dest_dir="" i src

	while [[ $# -gt 0 ]]; do
		case "$1" in
			-h|--help|help) usage; exit 0 ;;
			--setup) setup_only=1; shift ;;
			--force-download) force_dl=1; shift ;;
			--proxy)
				[[ -n "${2:-}" ]] || die "--proxy 后面要跟代理地址"
				PROXY_OPT=$2
				shift 2
				;;
			-o|--output)
				[[ -n "${2:-}" ]] || die "-o 后面要跟输出路径"
				out_opt=$2
				shift 2
				;;
			--) shift; break ;;
			-*) die "未知选项：$1（见 --help）" ;;
			*) args+=("$1"); shift ;;
		esac
	done
	while [[ $# -gt 0 ]]; do
		args+=("$1")
		shift
	done

	if [[ "$setup_only" -eq 1 ]]; then
		conv=$(resolve_converter "$force_dl")
		echo "转换器就绪：$conv"
		"$conv" --help >/dev/null 2>&1 || true
		exit 0
	fi

	if [[ ${#args[@]} -eq 0 ]]; then
		args=("$HERE")
		echo "未指定文件，默认扫描：$HERE（含子目录）"
	fi

	collect_inputs "${args[@]}"
	conv=$(resolve_converter "$force_dl")

	if [[ -n "$out_opt" ]]; then
		if [[ ${#INPUTS[@]} -eq 1 && "$out_opt" != */ && "${out_opt,,}" == *.pdf ]]; then
			dest=$out_opt
			convert_one "$conv" "${INPUTS[0]}" "$dest"
			echo "完成。"
			exit 0
		fi
		dest_dir=$out_opt
		mkdir -p "$dest_dir"
	fi

	i=0
	for src in "${INPUTS[@]}"; do
		dest=$(out_path_for "$src" "$dest_dir")
		convert_one "$conv" "$src" "$dest"
		i=$((i + 1))
	done
	echo "完成：$i 个文件。"
}

main "$@"
