#!/bin/bash
#
# diy-part2.sh —— 在 feeds、diy-part1、.config 都就位之后执行
#
# 相对分支原版的改动：
#   * 默认 LAN 地址统一成变量（原注释写 10.10.0.1、代码写 10.0.0.2）
#   * 改 IP 失败时会警告，不再静默保持 192.168.1.1
#   * Rust CI LLVM 的 patch 加了"是否命中"的判断（上游改了写法就不会白改）
#   * 从 workflow 的编译步骤搬过来 tailscale 的临时禁用逻辑，用 ENABLE_TAILSCALE 控制

set -euo pipefail

LAN_IP="${LAN_IP:-10.0.0.2}"

# ---------------- 1. 默认 LAN 地址 ----------------
GEN="package/base-files/files/bin/config_generate"
if [ -f "$GEN" ] && grep -q '192\.168\.1\.1' "$GEN"; then
  sed -i "s/192\.168\.1\.1/$LAN_IP/g" "$GEN"
  echo "默认 LAN 地址: $LAN_IP"
else
  echo "::warning::没能在 $GEN 里找到 192.168.1.1，默认 LAN 地址未修改，请人工确认"
fi

# ---------------- 2. Rust CI LLVM 工件 404 的规避 ----------------
# Rust 1.96.0 的 CI LLVM 工件可能 404，改成源码编 LLVM（与上游包里的 workaround 一致）
RUST_MK="feeds/packages/lang/rust/Makefile"
if [ -f "$RUST_MK" ]; then
  if grep -q 'llvm\.download-ci-llvm=true' "$RUST_MK"; then
    sed -i 's/--set=llvm\.download-ci-llvm=true/--set=llvm.download-ci-llvm=false/' "$RUST_MK"
    echo "已关闭 Rust CI LLVM 下载（改为源码编译）"
  else
    echo "Rust Makefile 里没有 download-ci-llvm=true，跳过（上游可能已修）"
  fi
else
  echo "::warning::没找到 $RUST_MK，Rust 相关包可能受影响"
fi

# ---------------- 3. tailscale 临时禁用 ----------------
# tailscale 要求 Go >= 1.27.1，而 25.12 自带的 golang 版本不够；虽然 diy-part1 已经把
# golang feed 换成 27.x，但这条链路还没验证通过，先用输入开关控制：
#   打开方式：workflow 手动运行时勾选 enable_tailscale
if [ "${ENABLE_TAILSCALE:-false}" != "true" ]; then
  if grep -qE '^CONFIG_PACKAGE_(tailscale|luci-app-tailscale-community|luci-i18n-tailscale-community[^=]*)=y$' .config; then
    n="$(grep -cE '^CONFIG_PACKAGE_(tailscale|luci-app-tailscale-community|luci-i18n-tailscale-community[^=]*)=y$' .config)"
    sed -i -E '/^CONFIG_PACKAGE_(tailscale|luci-app-tailscale-community|luci-i18n-tailscale-community[^=]*)=y$/d' .config
    echo "已临时移除 tailscale 相关配置（$n 项），如需保留请勾选 enable_tailscale"
  fi
fi

echo "==> diy-part2.sh 完成"
