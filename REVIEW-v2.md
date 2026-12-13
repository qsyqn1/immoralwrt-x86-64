# 分支审查 v2 · 基于 `copilot/stabilize-openwrt-build` 实际代码

> 依据：你上传的 `immoralwrt-x86-64-copilot-stabilize-openwrt-build.zip`
> （`.config` 8320 行 / 476 个软件包、`1.config` 旧副本、两套 workflow、两个 diy 脚本）
> 产出：`repo-optimized/` 下的可覆盖文件 + `changes.patch`

---

## 0. 先说你已经改对的地方

之前那份结论是基于公共基线（`qsyssr@bab3a25`）推的，拿到真实代码后有几条要撤回 —— 你这 44 个提交确实修了不少：

| 已修 | 说明 |
| --- | --- |
| 分支统一 | builder 与 checker 都已是 `openwrt-25.12`，不再"检测 A 编译 B" |
| feeds 顺序 | 改成 `feeds update/install` → `diy-part1`，所以 `rm -rf feeds/...` 现在**真的生效**了（基线里那几句是死代码） |
| Rust | `download-ci-llvm=false` 规避 CI 工件 404 |
| 目标目录 | 用 `find` 探测 targets 目录，比 `cd */ *` 稳 |

`.config` 也已经是 25.12 的：和 `1.config` 相比新增 59 个 `=y`（dropbear 新选项、binutils 2.44 等）、
移除 14 个（`LINUX_6_6`、`PCAP_DNSPROXY_*` 等），属于正常迁移痕迹，没有再跑一遍推导。

---

## 1. 仍然存在、并且会实际影响你的问题

### P0-00（已实际失败）openwrt-bandix 上游 main 的版本号是占位符 `null`

2026-12-13 那次构建就是卡在这里：

```
make[2] -C package/openwrt-bandix/openwrt-bandix download
  ERROR: package/openwrt-bandix/openwrt-bandix failed to build.
```

原因在包自己的 Makefile（`timsaya/openwrt-bandix` **main 分支**，作者 12-11 刚推过）：

```make
PKG_VERSION:=null
RUST_BANDIX_VERSION:=null
PKG_SOURCE_URL:=https://github.com/timsaya/bandix/releases/download/v$(RUST_BANDIX_VERSION)
```

于是下载地址变成 `.../download/vnull/bandix-null-x86_64.tar.gz` → 404。
作者的发版脚本只在打 tag 时把版本号替换掉，你 clone 默认分支正好拿到占位符。

巧的是 Makefile 里 x86_64 的 `PKG_HASH:=a951a64b…` 与 v0.12.12 的
`bandix-0.12.12-x86_64-unknown-linux-musl.tar.gz` 的 sha256 **完全一致** ——
说明只需要版本号，不需要改 hash。

**修复**：克隆固定到 tag `v0.12.12-r3`（`PKG_VERSION:=0.12.12`，hash 与资产一致）。
这也是所有第三方插件的通用建议：**固定 tag/commit**，别跟默认分支。

### P0-0（本次构建日志暴露的）golang 换源让所有 Go 包失去了工具链

`diy-part1.sh` 里：

```bash
rm -rf feeds/packages/lang/golang
git clone https://github.com/sbwml/packages_lang_golang -b 27.x feeds/packages/lang/golang
```

构建日志里刷屏的就是它的后果：

```
WARNING: Makefile 'package/feeds/packages/adguardhome/Makefile' has a build dependency
         on 'golang1.27/host', which does not exist
（cloudflared / tailscale / telegraf / xray-core 同样）
```

原因：25.12 的 Go 包**全部写死** `PKG_BUILD_DEPENDS:=golang1.27/host`
（我核对了 `immortalwrt/packages@openwrt-25.12` 里的 adguardhome / tailscale / cloudflared / xray-core，
四个都是这一行），而上游 `lang/golang/` 下正好有 `golang1.27`，版本是 **Go 1.27.4**。

sbwml 那个仓库的 Makefile 是 `PKG_NAME:=golang`（1.27.5），**包名不是 `golang1.27`**，
整目录替换之后 `golang1.27` 就从依赖图里消失了。

影响：`make download` 只是解析依赖、不做编译，所以现在看着还能跑；**进入编译阶段后，
adguardhome（你 `.config` 里是 `=y`）会因为找不到 `golang1.27` 的工具链目标而失败**，
典型报错是 `No rule to make target '.../staging_dir/host/stamp/.golang1.27_installed'`。

顺带纠正一个误判：tailscale 要求 Go >= 1.27.1，上游 `golang1.27` = **1.27.4 早就满足**；
日志里那句"runner 上实际是 1.26.10"说的是 `actions/setup-go` 装的宿主 Go，
和编译软件包用的 `golang1.27/host`（OpenWrt 自己从源码编）不是一回事。
所以"禁用 tailscale"这层 workaround 其实是多余的。

**修复**：删掉这两行，Go 版本交给 feed。新版 `diy-part1.sh` 已经删了，
并把 `enable_tailscale` 默认改成 `true`。

> 如果以后确实需要比 feed 更新的 Go（比如某个包 go.mod 要求 1.27.5），不要整目录替换，
> 有两种安全做法：① 等上游 feed 升级；② 克隆 sbwml 的仓库后把
> `PKG_NAME:=golang` 改成 `PKG_NAME:=golang1.27`（同时保留目录结构），
> 让包名和整棵树的依赖对齐 —— 后者属于非常规操作，每次上游变动都要重新检查。

### P0-1 缓存每次都被自己删掉（这就是"越编越慢"的主因）

原版顺序：

```
107: actions/cache  path: /workdir/openwrt/dl      ← 先把 dl 还原到 openwrt/ 下
123: 克隆源代码
137:   rm -rf openwrt                              ← 把这个目录连同 dl 一起删了
```

缓存是恢复了，紧接着第 137 行 `rm -rf openwrt` 又把它清空，等于每次都从零下载。
**修复**：缓存步骤挪到 clone 之后（新文件里已经是这个顺序）。

### P0-2 ccache 从来没有生效过（两个独立的错）

- 缓存路径写的是 `/workdir/openwrt/ccache`，OpenWrt 实际用的是 `$(TOPDIR)/.ccache`
  （`rules.mk:354`：`CCACHE_DIR := $(if $(CONFIG_CCACHE_DIR),…,$(TOPDIR)/.ccache)`）；
- `.config` 里没有 `CONFIG_CCACHE=y`，而且它在 `config/Config-devel.in` 里是
  `bool "Use ccache" if DEVEL` —— **不开 `CONFIG_DEVEL` 的话，写了也会被 `make defconfig` 丢掉**。

你的 `.config` 现在是 `# CONFIG_DEVEL is not set`，所以这条路完全没走通。
**修复**：缓存 `.ccache`，构建时追加 `CONFIG_DEVEL=y` / `CONFIG_CCACHE=y`，上限 1 GB（和 dl 共用 10 GB 配额）。

### P0-3 tailscale 是被"悄悄"删掉的

`.config` 里明确写着：

```
CONFIG_PACKAGE_tailscale=y
CONFIG_PACKAGE_luci-app-tailscale-community=y
CONFIG_PACKAGE_luci-i18n-tailscale-community-zh-cn=y
```

但编译步骤里有：

```bash
sed -i '/CONFIG_PACKAGE_tailscale/d' .config
sed -i '/CONFIG_PACKAGE_luci-app-tailscale/d' .config
make defconfig
```

后果有两个：
1. 固件里没有 tailscale，但仓库里那份 `.config` 看上去是"有"的 —— 下次谁看配置都会误判；
2. `luci-i18n-tailscale-community-zh-cn` 没被删。它要么把 `luci-app-tailscale-community`
   重新拉回来（那这次 `defconfig` 又白做），要么在菜单里留一个点不开的语言包。

另外这两个 `sed` 用的是前缀匹配（`luci-app-tailscale`），会把未来的
`luci-app-tailscale-xxx` 一起误删。

**修复**：搬到 `diy-part2.sh`，三组配置一起精确删除，并且由 workflow 输入
`enable_tailscale` 控制。P0-0 修好之后这个开关默认打开（tailscale 本来就能编），
只有在 Go 版本确实不够时才需要关掉。

### P0-4 升级插件要访问 GitHub，但仓库是私有的

`diy-part1.sh:49` 克隆了 `qsyqn1/luci-app-onlineupgrade`，这是设备端的在线升级插件。
它必然要去 `api.github.com` 查 Release —— 而 `qsyn1/immoralwrt-x86-64` 匿名访问是 404。

所以：**除非仓库 public（或插件里塞了 token），设备上点"检查更新"一定失败**。
这条我没法在代码里修，需要你决定：

- 方案 A：把固件仓库设为 public（推荐，固件本身没什么可藏的）；
- 方案 B：插件支持填 token（相当于把 PAT 放进固件，不推荐）；
- 方案 C：另开一个 public 的 releases 仓库，构建完把产物同步过去。

### P1-5 `@main` / `@master` 和过期 action

| 位置 | 原写法 | 新写法 |
| --- | --- | --- |
| 上传 artifact ×2 | `actions/upload-artifact@main` | `@v7` |
| 发布 | `softprops/action-gh-release@master` | `@v3` |
| 删 run | `Mattraks/delete-workflow-runs@main` | 删掉，改 `gh run delete` |
| 删旧版 | `dev-drprasad/delete-older-releases@master` | 删掉，改 `gh release delete` |
| 检出 | `actions/checkout@v4` | `@v7` |
| 缓存 | `actions/cache@v4` / checker 里 `@v3` | `@v6` |

`@main`/`@master` 的问题不是洁癖：作者推个 breaking change，你的构建当天全红；更糟的是
这两个第三方 action 拿着 `contents: write` 的 token。

### P1-6 没有 permissions / concurrency / timeout

- 缺 `permissions`：token 权限取决于仓库默认设置，checker 的 dispatch 可能直接 403；
- 缺 `concurrency`：定时任务 + 手动 + dispatch 可以同时跑两份，双倍计费、抢同一份缓存；
- 缺 `timeout-minutes`：默认 360 分钟。你这套是 476 个包 + Rust + Go，冷编译超 6 小时完全可能，
  超时后 job 被 kill，日志只留半截。

### P1-7 编译失败也可能发 Release

`生成发布标签` 的 `if` 只判断 `UPLOAD_RELEASE == 'true' && !cancelled()`，不看编译结果。
编译失败时（`bin/` 里可能已有半成品）照样能走到 `gh-release`，发一个空 Release 或旧产物，
还会被标成 latest。新版所有发布步骤都挂了隐式 `success()`，并加了
`if-no-files-found: error` + `fail_on_unmatched_files: true`。

### P1-8 `make -j1 tools/install` 白等半小时以上

```bash
make -j1 tools/install || make -j1 tools/install V=s
```

host tools 串行编，4 核上要 40~60 分钟；并行 10~20 分钟。担心 OOM 的话应该减 `-j`，
而不是直接 `-j1`。而且失败后那条 `||` 基本是从半成品重来一遍。
新版直接 `make -j$(nproc)`（依赖链本来就会先编 tools），失败才退化成 `-j1 V=s`。

### P1-9 `rm -rf build_dir/host/build-gcc` 是空操作

`build_dir` 不在缓存里，全新环境这个目录本来就不存在；真存在时删掉只会强制重编 host gcc。

### P1-10 `find ./ | grep Makefile | grep xxx | xargs rm -f` 有坑

```bash
find ./ | grep Makefile | grep v2ray-geodata | xargs rm -f
```

三个问题：遍历整棵树（慢）；把树里**任何**路径含 `v2ray-geodata` 的 Makefile 都删掉；
匹配为空时 `xargs` 还是会执行一次无参数的 `rm -f`（报错但被 `set -e` 之外的上下文吞掉）。
新版换成定向删除 + `find package/feeds -xtype l -delete` 清悬空软链。

### P1-11 golang / mosdns / v2ray-geodata 是全量克隆

```bash
git clone https://github.com/sbwml/packages_lang_golang -b 27.x feeds/packages/lang/golang
git clone https://github.com/sbwml/luci-app-mosdns -b v5 package/mosdns
git clone https://github.com/sbwml/v2ray-geodata package/v2ray-geodata
```

都没带 `--depth=1`。golang 仓库不小，每次多花几分钟。新版全部浅克隆。

### P1-12 克隆完不校验，路径写错就静默少包

原版（以及基线的 `romupdate` 那次）都证明过：`git clone` 成功 ≠ 插件会被编译。
新版每个克隆后检查目录里有没有 `Makefile`，没有就 `::error::` 直接失败。

### P1-13 没有校验和、Release 说明是空的

`touch release.txt` + `body_path: release.txt`，等于每次发一个没有说明的 Release，
附件也没有 `sha256sums`。新版发布 `sha256sums`（`hash *文件名`，和 OpenWrt 自带格式一致）、
`build-info.txt`、`config.actual`、`config.dropped`、`pkg-revisions.txt`，
body 里列出上游 commit、`.config` 校验、tailscale 开关状态和完整校验和。

### P1-14 checker 的 cron 语义不对

```yaml
- cron: 0 */72 * * *
```

小时字段范围是 0-23，`*/72` 只能命中 0 —— 实际是**每天 0 点**跑，不是每 72 小时。
新版改成 `0 4 */3 * *`（每 3 天 04:00 UTC），并把 `cache@v3`、`peter-evans@v2`、
`Mattraks@v2` 全部换掉。

### P2-15 rootfs 分区 6144 MiB

`.config` 是 `CONFIG_TARGET_ROOTFS_PARTSIZE=6144`，x86 一次出 4 张
（squashfs/ext4 × legacy/efi）+ `rootfs.tar.gz`。镜像大 → 压缩、算 sha256、上传 artifact、
传 Release 全都跟着变慢，磁盘也更容易在中途爆。用不到 6 GiB 就降到 2048 左右
（`config.append` 里留了注释开关）。

### P2-16 `1.config` 是 300 KB 的旧副本

它比现在的 `.config` 少 59 个 `=y`、多 14 个（`LINUX_6_6` 等），已经不是有效配置了。
留着只会让人改错文件。建议删掉；真要留版本历史，git 本身就是。

### P2-17 其它小问题

- `diy-part1.sh` 有两个 shebang（第 1 行、第 20 行）；
- `diy-part2.sh` 注释写"10.10.0.1"、代码是 `10.0.0.2`；
- workflow 里 `/mnt` 检查算出的 `mnt_exists` 从头到尾没用过，`df -h` 也重复了三次；
- `newsqualychen/.config` 是上游遗留的 449 字节片段，和主配置无关。

---

## 2. 我改了什么（文件级）

| 文件 | 改动 |
| --- | --- |
| `.github/workflows/ImmortalWrt-builder.yml` | 缓存挪到 clone 后；ccache 真启用；action 固定版本；permissions/concurrency/timeout；失败不发布；sha256sums + 构建信息；配置守卫 + `config.dropped`；tailscale 逻辑移出；删掉死代码和 `-j1 tools` |
| `.github/workflows/update-checker.yml` | `cache@v6`；`gh api` 触发；cron 修正；permissions；`gh run delete` 清理 |
| `diy-part1.sh` | 全部浅克隆；定向删包 + 清悬空软链；Makefile 校验；`pkg-revisions.txt`；去掉双 shebang |
| `diy-part2.sh` | LAN IP 变量化 + 校验；Rust patch 加命中判断；tailscale 三组配置精确删除，受 `ENABLE_TAILSCALE` 控制 |
| `install-env.sh` | 承接 workflow 里那份 apt 列表（内容不变），CI 直接调用，本地也能用 |
| `required-symbols.txt` | **新增**：`defconfig` 后核对，`!` 开头硬失败 |
| `config.append` | **新增**：只放构建方式相关的开关（镜像大小） |
| `README.md` | 重写：步骤顺序、产物、缓存、tailscale 开关、本地编译 |

`.config` 我没有动 —— 它已经是 25.12 的状态，改动应该由你自己 `menuconfig` 决定。

---

## 3. 行为变化（需要你知道）

- 手动运行多了输入 `enable_tailscale`（默认 `true`，即保留 tailscale；P0-0 修好之后它本来就能编）。
- 新增三种附件：`build-info.txt`、`config.dropped`、`pkg-revisions.txt`（连同 `config.actual`、`sha256sums`）。
- artifact 名、Release tag 格式（`YYYY.MM.DD-HHMM`）、保留策略（3 个 Release / 5 次 run）都不变。
- 第一次跑完之后，`config.dropped` 里如果出现你认识的包，说明它被 `defconfig` 丢了，需要回到 `.config` 补。

---

## 4. 应用方法

**方式一：直接覆盖**（最省事）

把 `repo-optimized/` 里的 8 个文件按原路径覆盖到仓库，`git add -A && git commit`。
`required-symbols.txt`、`config.append` 是新文件，放仓库根目录。

**方式二：打补丁**

```bash
git apply --check changes.patch   # 先干跑
git apply changes.patch
```

**方式三：网页操作**

GitHub 网页上逐个文件编辑/新建。`diy-part1.sh`、`diy-part2.sh`、`install-env.sh` 是脚本，
Windows 上提交可能丢执行位，workflow 里我加了兜底 `chmod +x`，但建议顺手确认一下
文件页面的权限标记。

---

## 5. 还需要你验证的三件事

1. **确认 P0-0 的修复**：删掉 golang 换源后，日志里不该再出现
   `golang1.27/host ... does not exist`，并且 adguardhome / tailscale 都能编过。
   如果还有包报 Go 版本不够，看那个包源码树里的 `go.mod` 要求的版本，
   和 `feeds/packages/lang/golang/golang1.27/Makefile` 的 `GO_VERSION_PATCH` 对比。
2. **仓库可见性**：在线升级插件要能匿名访问 Release，见 P0-4。
3. **镜像大小**：6144 MiB 是不是真的需要；不需要就改 `config.append`。
