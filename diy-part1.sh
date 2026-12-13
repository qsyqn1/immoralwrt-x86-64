#!/bin/bash
#
# diy-part1.sh —— 在 feeds update / install 之后执行
#
# 注意：本分支的步骤顺序和 P3TERX 模板是相反的（模板里 diy-part1 在 feeds 之前）。
# 这里能直接改 feeds/ 里的内容，正是因为 feeds 已经装好了；别把步骤顺序调回去。
#
# 做的事：
#   1. 用 sbwml/packages_lang_golang 的 27.x 替换 feeds 里的 golang
#      （tailscale 等包要求 Go >= 1.27.1，25.12 自带的不够）
#   2. 从 feeds 里摘掉 v2ray-geodata / mosdns / luci-app-mosdns，改用 sbwml 的版本
#   3. 克隆自定义插件到 package/
#
# 相对分支原版的改动：
#   * 所有克隆都加 --depth 1（原来 golang / mosdns / v2ray-geodata 是全量克隆）
#   * `find ./ | grep Makefile | grep xxx | xargs rm -f` 换成定向删除 + 清悬空软链
#     （原写法遍历整棵树，匹配为空时 xargs 还会执行一次无参数的 rm）
#   * 每个插件克隆后检查 Makefile，路径写错立刻失败，而不是编译时少个包
#   * 记录 pkg-revisions.txt，方便复现某一次构建

set -euo pipefail

REVISIONS=""
if [ -n "${GITHUB_WORKSPACE:-}" ]; then
  REVISIONS="$GITHUB_WORKSPACE/pkg-revisions.txt"
  : > "$REVISIONS"
fi

# clone_pkg <目标目录> <仓库> [分支/tag]
clone_pkg() {
  local dir="$1" url="$2" ref="${3:-}"
  local dest="package/$dir"

  echo "==> $dir <= $url ${ref:+@ $ref}"
  rm -rf "$dest"
  if [ -n "$ref" ]; then
    git clone --depth 1 --single-branch --branch "$ref" "$url" "$dest"
  else
    git clone --depth 1 --single-branch "$url" "$dest"
  fi

  if [ -z "$(find "$dest" -name Makefile -print -quit)" ]; then
    echo "::error::$dest 里没有 Makefile，插件路径不对，编译时会被静默忽略" >&2
    exit 1
  fi

  local sha
  sha="$(git -C "$dest" rev-parse HEAD)"
  echo "    $dir @ $sha"
  if [ -n "$REVISIONS" ]; then
    printf '%s %s %s\n' "$dir" "$url" "$sha" >> "$REVISIONS"
  fi
}

# ---------------- 1. 关于 golang feed：不要替换 ----------------
# 25.12 的 Go 包全部写死了 PKG_BUILD_DEPENDS:=golang1.27/host
# （adguardhome / tailscale / cloudflared / telegraf / xray-core … 都是），
# 而 feeds/packages 里正好有 golang1.27，版本是 Go 1.27.4 —— tailscale 要求的
# >= 1.27.1 本来就已经满足。
#
# 之前这里用 sbwml/packages_lang_golang@27.x 把整个 lang/golang 目录替换掉，
# 那个仓库提供的包名是 golang（1.27.5），不是 golang1.27，于是所有 Go 包在
# make 阶段都会报：
#   WARNING: Makefile '...' has a build dependency on 'golang1.27/host', which does not exist
# 编译到 adguardhome 时会直接找不到工具链而失败。
#
# 结论：Go 版本交给上游 feed，不要整目录替换。真要换版本，先把包名对齐（见 REVIEW-v2.md）。
echo "==> 使用 feeds 自带的 golang1.27（不替换 golang feed）"

# ---------------- 2. 摘掉 feeds 里要覆盖的包 ----------------
# 先删 package/feeds 下的软链，再删 feeds 里的源码目录；最后统一清一次悬空链接
for p in v2ray-geodata mosdns luci-app-mosdns luci-app-lucky luci-app-easytier luci-app-adguardhome; do
  for link in package/feeds/*/"$p"; do
    if [ -e "$link" ] || [ -L "$link" ]; then
      echo "移除 feeds 包: $link"
      rm -rf "$link"
    fi
  done
done
rm -rf feeds/packages/net/v2ray-geodata \
       feeds/packages/net/mosdns \
       feeds/luci/applications/luci-app-mosdns \
       feeds/luci/applications/luci-app-lucky \
       feeds/luci/applications/luci-app-easytier \
       feeds/luci/applications/luci-app-adguardhome
find package/feeds -maxdepth 2 -xtype l -delete 2>/dev/null || true

# ---------------- 3. 自定义插件 ----------------
# 第三方插件建议固定 tag/commit：timsaya/openwrt-bandix 就是个现成例子 ——
# 它 main 分支的 Makefile 里 PKG_VERSION / RUST_BANDIX_VERSION 是占位符 "null"
# （作者 12-11 推的），于是下载地址变成 .../releases/download/vnull/bandix-null-x86_64.tar.gz，
# make download 直接 404。固定到 v0.12.12-r3 就正常（hash 与 v0.12.12 资产一致）。
clone_pkg mosdns                          https://github.com/sbwml/luci-app-mosdns v5
clone_pkg v2ray-geodata                   https://github.com/sbwml/v2ray-geodata
clone_pkg lucky                           https://github.com/gdy666/luci-app-lucky
clone_pkg luci-app-easytier               https://github.com/EasyTier/luci-app-easytier
clone_pkg luci-app-adguardhome            https://github.com/rufengsuixing/luci-app-adguardhome
clone_pkg luci-app-bandix                 https://github.com/timsaya/luci-app-bandix
clone_pkg openwrt-bandix                  https://github.com/timsaya/openwrt-bandix v0.12.12-r3
clone_pkg luci-app-tailscale-community    https://github.com/Tokisaki-Galaxy/luci-app-tailscale-community
clone_pkg luci-app-onlineupgrade          https://github.com/qsyqn1/luci-app-onlineupgrade
clone_pkg OpenClash                       https://github.com/vernesong/OpenClash

echo "==> diy-part1.sh 完成"
