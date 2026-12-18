#!/usr/bin/env bash
# 应用本仓库对子模块的改动（竖排排版 / 系统键盘 / 中文翻译）。
# 用法：在 koreader 仓库根目录执行
#   git submodule update --init --recursive
#   bash patches/apply-all.sh
set -euo pipefail

cd "$(dirname "$0")/.."

apply() {
    local dir="$1" patch="$2"
    printf '==> %s\n' "$patch"
    if git -C "$dir" apply --check "$PWD/$patch" 2>/dev/null; then
        git -C "$dir" apply "$PWD/$patch"
        echo "    applied"
    elif git -C "$dir" apply --reverse --check "$PWD/$patch" 2>/dev/null; then
        echo "    already applied, skipped"
    else
        echo "    FAILED: 子模块 $dir 的代码与补丁冲突（是否已是其他版本？）" >&2
        exit 1
    fi
}

apply base                                  patches/01-koreader-base.patch
apply base/thirdparty/kpvcrlib/crengine     patches/02-crengine-vertical.patch
apply l10n                                  patches/03-l10n-zh.patch
apply platform/android/luajit-launcher      patches/04-luajit-launcher-ime.patch

echo
echo "补丁应用完成，可以开始构建："
echo "  ./kodev release android-arm64     # 或 make TARGET=android-arm64 update"
