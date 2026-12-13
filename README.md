# immoralwrt-x86-64

Fork 自 [P3TERX/Actions-OpenWrt](https://github.com/P3TERX/Actions-OpenWrt)，
用 GitHub Actions 给 x86-64 设备自动编译 [immortalwrt](https://github.com/immortalwrt/immortalwrt) 固件。

- 上游分支：`openwrt-25.12`
- 目标：`x86/64` → `generic`（squashfs / ext4，legacy / EFI 全套 + `rootfs.tar.gz`）
- 触发：每 3 天检查上游提交自动触发，或在 Actions 页面手动 `Run workflow`

## 工作流

| 文件 | 作用 |
| --- | --- |
| `.github/workflows/ImmortalWrt-builder.yml` | 编译 + 发布 |
| `.github/workflows/update-checker.yml` | 上游提交检测，有更新就 dispatch 一次构建 |
| `diy-part1.sh` | feeds 装好之后：换 golang feed、摘掉要覆盖的 feeds 包、克隆自定义插件 |
| `diy-part2.sh` | 写配置阶段：默认 LAN 地址、Rust LLVM workaround、tailscale 开关 |
| `install-env.sh` | 编译依赖（CI 和本地共用） |
| `required-symbols.txt` | `make defconfig` 之后的配置核对清单 |
| `config.append` | 只跟构建方式有关的配置开关（镜像大小等） |

> 注意步骤顺序：`feeds update/install` → `diy-part1` → 写 `.config`/`files` → `diy-part2` →
> `make defconfig`。`diy-part1` 之所以能直接改 `feeds/`，就是因为它跑在 feeds 之后，
> 别把这个顺序调回 P3TERX 模板的"feeds 之前"。

## 产物

每次成功构建会：

1. 上传 artifact `OpenWrt_firmware_x86-64_<日期>`（保留 14 天）；
2. 发一个 tag 为 `YYYY.MM.DD-HHMM` 的 Release，附件里带
   `sha256sums`、`build-info.txt`、`config.actual`、`config.dropped`、`pkg-revisions.txt`；
3. 删掉除最新 3 个之外的旧 Release 和除最近 5 次之外的旧 run。

`build-info.txt` 记录了上游 commit、`.config` 的 sha256、构建机配置；
`config.dropped` 是"原来 `=y`、`defconfig` 之后消失"的符号清单 —— 换分支或改插件后先看它。

## 缓存

- `dl`（源码包）：按分支 + `.config`/DIY 脚本的 hash 做 key；
- `.ccache`：OpenWrt 的 ccache 默认目录是 `$(TOPDIR)/.ccache`
  （由 workflow 自动追加 `CONFIG_DEVEL=y` + `CONFIG_CCACHE=y` 开启，上限 1 GB）。

GitHub 的仓库缓存总额度是 10 GB，`dl` 和 ccache 共用，所以 ccache 上限设得比较保守；
觉得 ccache 抢了 `dl` 的空间就把 `CCACHE_MAXSIZE` 调小。

## 关于 golang / tailscale

25.12 的 Go 包（adguardhome、tailscale、cloudflared、telegraf、xray-core …）都硬编码依赖
`golang1.27/host`，上游 feed 里就有 `golang1.27`（Go 1.27.4）。
**不要整目录替换 `feeds/packages/lang/golang`** —— 换个只提供 `golang` 包名的仓库，
所有 Go 包都会报 `has a build dependency on 'golang1.27/host', which does not exist`，
编译到 adguardhome 时直接失败。

tailscale 要求 Go >= 1.27.1，1.27.4 已满足，所以默认保留 tailscale。
只有在 Go 版本确实不够、需要临时出一版固件时，才在 Run workflow 里把 `enable_tailscale` 取消勾选，
`diy-part2.sh` 会把 `tailscale` / `luci-app-tailscale-community` / 对应 i18n 三组配置一起摘掉。

## 本地编译

```bash
sudo ./install-env.sh
git clone --depth 1 -b openwrt-25.12 https://github.com/immortalwrt/immortalwrt openwrt
cd openwrt
./scripts/feeds update -a && ./scripts/feeds install -a
bash ../diy-part1.sh
cp ../.config .config && cat ../config.append >> .config
bash ../diy-part2.sh
make defconfig
make -j$(nproc)
```

## 修改配置

在本地 `make menuconfig` 之后，用 `./scripts/diffconfig.sh > .config` 生成精简配置，
或者直接把 `openwrt/.config` 整份拷回仓库根目录（当前仓库用的是完整配置）。
改完记得看下次构建的 `config.dropped`，确认没有意外丢包。
