#!/usr/bin/env bash
#
# install-env.sh —— 编译依赖（内容 = 分支原版 workflow 里那份 apt 列表）
#
# 本地编译：  sudo ./install-env.sh
# CI 里：     sudo -E bash ./install-env.sh
#
# 以前 apt 列表写在 workflow 里，本地编译没得用；现在两份合成一份。
# 加包就往这里加，CI 会跟着变。

set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then SUDO="sudo"; else SUDO=""; fi
export DEBIAN_FRONTEND=noninteractive

$SUDO apt-get update
$SUDO apt-get install -y --no-install-recommends \
  ack antlr3 asciidoc autoconf automake autopoint \
  binutils bison build-essential bzip2 ccache clang cmake cpio curl \
  device-tree-compiler ecj fastjar flex gawk gettext git g++ \
  libglib2.0-dev libgmp3-dev libmpc-dev libmpfr-dev libncurses-dev \
  libreadline-dev libssl-dev libtool llvm lld make nano ninja-build \
  p7zip p7zip-full patch pkgconf python3 python3-dev python3-setuptools \
  python3-pyelftools qemu-utils rsync scons squashfs-tools subversion swig \
  texinfo uglifyjs unzip vim wget xz-utils zlib1g-dev

$SUDO apt-get clean
