#!/bin/bash
# 快照管理 — 请使用 5-kvm_snapshot.sh
exec "$(cd "$(dirname "$(readlink -f "$0")")" && pwd)/5-kvm_snapshot.sh" "$@"
