# UPS Monitor

现代、响应式的 UPS（不间断电源）监控面板，为 OpenWrt / ImmortalWrt 路由器提供 NUT（Network UPS Tools）实时状态展示。

数据来自路由器本机的 NUT 服务（`upsc`），前端使用 Vue 3 + TypeScript + ECharts 构建。面板**内嵌在 LuCI 里**：登录 LuCI 后从「服务 → UPS Monitor」进入，数据接口同样要求 LuCI 登录会话，不会匿名暴露 UPS 状态。

## 功能

- UPS 在线状态、电池电量、剩余时间、电池电压与温度
- 输入/输出电压、频率、负载百分比与功率
- 最近 60 个采样点的趋势图（电量、负载、输入电压）
- 每 5 秒自动刷新，可手动开关
- 适配桌面和手机浏览器
- 支持多台 UPS（`/ups/?ups=<名称>`）

## 安装

### 前置条件

路由器上需要有一个可用的 NUT 服务端，并且 `upsc <名称>` 能读到数据：

```sh
# ImmortalWrt / OpenWrt SNAPSHOT (apk)
apk add nut-server nut-upsc nut-upscmd nut-driver-blazer_usb

# OpenWrt / ImmortalWrt 24.10 及更早 (opkg)
opkg install nut-server nut-upsc nut-upscmd nut-driver-blazer_usb

upsc ups
```

本项目的默认配置针对 INNO TECH USB to Serial（USB ID `0665:5161`，Megatec/Q1 协议），使用 `blazer_usb` 驱动（`nut-driver-blazer_usb`）；HID 类 UPS 通常使用 `usbhid-ups`（`nut-driver-usbhid-ups`）。驱动二进制由 `nut-driver-*` 包安装（ImmortalWrt 25.12 为 `/lib/nut/`，上游 SDK 为 `/usr/libexec/nut/`），由 `nut-server` 的 init 脚本调用，本项目不硬编码该路径。

`upsc` 没有输出时，先按 [NUT 文档](https://networkupstools.org/docs/user-manual.chunked/index.html) 或 `luci-app-nut` 的界面配置 `/etc/config/nut_server`。

### 从 Release 安装

在 [Releases](https://github.com/ospfx/ups-monitor/releases) 下载与系统匹配的包：

| 系统 | 包格式 | 安装命令 |
|------|--------|----------|
| ImmortalWrt / OpenWrt SNAPSHOT（apk） | `.apk` | `apk add --allow-untrusted ./luci-app-ups-monitor-*.apk` |
| OpenWrt / ImmortalWrt 24.10 及更早（opkg） | `.ipk` | `opkg install ./luci-app-ups-monitor_*.ipk` |

包管理器会从软件源自动补齐依赖：

- `luci-base`：LuCI 本体（提供菜单和页面框架）
- `nut-server`：NUT 服务端（`upsd`，提供 UCI 配置和 init 脚本）
- `nut-upsc`：提供 `upsc` 命令（同时会带上 `nut`、`nut-common`）
- `nut-upscmd`：提供 `upscmd`（面板里的 UPS 即时命令）
- `nut-driver-blazer_usb`：默认配置使用的驱动（Megatec/Q1 USB）

离线安装时需要先手动安装这些依赖。

### 访问

- LuCI 网页 →「服务」→「UPS Monitor」，面板在 LuCI 内容区中打开
- 多台 UPS：`http://<路由器IP>/cgi-bin/luci/admin/services/ups-monitor?ups=ups2`，或面板地址后加 `?ups=ups2`

面板本身是 `/ups/` 下的静态页面，但数据来自 `/cgi-bin/luci/admin/services/ups-monitor/data`，必须带有效的 LuCI 登录会话。未登录时直接打开 `/ups/` 只会提示无法连接。

## 配置

本包安装一份与 stock `nut-server` 兼容的默认 UCI 配置，并复用 `nut-server` 的配置生成机制：

| 文件 | 说明 |
|------|------|
| `/etc/config/nut_server` | 默认 `config driver 'ups'`（`blazer_usb`/`auto`，`0665:5161`）、`config upsd 'upsd'`（`runas 'nut'`）、`config listen_address 'listen'`（`127.0.0.1:3493`）以及用户 `admin`/`monuser` |
| `/var/etc/nut/ups.conf`、`upsd.conf`、`upsd.users` | 由 stock `nut-server` init 脚本（以及 `/usr/lib/nut/uci-to-nut.sh` 兜底）从 UCI 生成，每次启动/重启都会重新生成 |
| `/etc/hotplug.d/usb/20-nut-ups` | 授予 `nut` 用户对 USB UPS 设备节点（`/dev/bus/usb/...`、`/dev/hidraw*`）的访问权限 |

- 安装脚本只在**没有** `config driver` 段时合并默认配置，不会覆盖已有配置。
- 在 LuCI 面板「配置」页保存后，会写回 `/etc/config/nut_server`、重新生成 NUT 配置并重启 `nut-server`。
- 默认的 `blazer_usb` 通过 libusb 访问 `/dev/bus/usb/001/00x`；`nut-server` 依据 `vendorid`/`productid` 调整权限，插拔后由 hotplug 脚本兜底。

常用 NUT 变量：

| 变量 | 用途 | 缺失时显示 |
|------|------|-----------|
| `battery.charge` | 电池电量 | 0% |
| `battery.runtime` | 剩余时间（秒） | 0 分钟 |
| `ups.load` | 负载百分比 | 0% |
| `input.voltage` / `output.voltage` | 输入/输出电压 | 0 V |
| `ups.status` | `OL` / `OB` / `OFF` | 未知 |
| `ups.realpower` | 实际功率（W） | 由额定功率 × 负载估算 |
| `ups.beeper.status` | 蜂鸣器状态（`enabled`/`disabled`/`muted`） | 空字符串 |
| `ups.test.result` | 最近一次自检结果 | 空字符串 |
| `ups.alarm` | 当前告警文本 | 空字符串 |

不同品牌 UPS 暴露的变量不同，缺失的项显示 0 属于正常现象。

## 卸载

```sh
apk del luci-app-ups-monitor     # apk 系统
opkg remove luci-app-ups-monitor # opkg 系统
```

`/etc/config/nut_server` 是 `nut-server` 的 conffile，`/etc/hotplug.d/usb/20-nut-ups` 由安装脚本生成，二者都不会被自动删除；如不再需要可手动删除：

```sh
rm -f /etc/config/nut_server /etc/hotplug.d/usb/20-nut-ups
```

## 常见问题

**页面能打开，但数值全是 0 或「未知」**

说明 CGI 正常工作但 NUT 没有数据。SSH 登录路由器执行：

```sh
uci show nut_server          # 应有 config driver 'ups' 段
upsc ups                     # 应有 battery.charge / ups.status 等变量
ls -l /dev/bus/usb/001/      # blazer_usb 需要 nut 用户可读写对应节点
```

没有 `config driver` 段说明默认配置没有安装成功，可重新安装本包或执行 `/etc/init.d/nut-server restart`；`upsc` 无输出时先按 [NUT 文档](https://networkupstools.org/docs/user-manual.chunked/index.html) 修好 NUT 服务。

**页面提示「无法连接 UPS 服务」**

先确认已登录 LuCI（刷新页面重新登录），再检查数据接口能否在会话内返回 JSON。也可以在 LuCI 里打开「服务 → UPS Monitor」直接看面板。接口 404 时确认 LuCI 路径是 `/cgi-bin/luci`（本包按默认路径安装）。

**趋势图一直为空**

趋势数据只保存在浏览器内存中，页面打开后每 5 秒采一个点，刷新页面会清空。

**安装时提示依赖缺失**

先 `apk update` / `opkg update`，或手动安装 `luci-base` 和 `nut-upsc`。

## 安全说明

面板入口和数据接口都挂在 LuCI 的 `admin` 下，未登录无法取得 UPS 数据；`/ups/` 只是静态前端资源，不含数据。仍然不建议把 LuCI 暴露到公网。

## 开发

见 [DEVELOPMENT.md](DEVELOPMENT.md)。

## 许可证

[MIT](LICENSE)
