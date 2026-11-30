# 版本号管理规范

本项目遵循 [语义化版本 2.0.0](https://semver.org/lang/zh-CN/) 规范。

## 版本号格式

版本号格式为 `MAJOR.MINOR.PATCH`（主版本号.次版本号.补丁号）

### 主版本号（MAJOR）

**何时增加**：不兼容的 API 变更或重大架构调整

**示例**：
- 数据接口返回格式变更，导致前端需要修改代码
- 移除已有功能或 API
- 配置文件格式不兼容的变更
- 重写核心模块

**当前版本**: `1.x.x` - 初始稳定版本

---

### 次版本号（MINOR）

**何时增加**：向后兼容的新功能添加

**示例**：
- 添加 NUT 配置页面
- 添加 UPS 控制功能（自检/蜂鸣/关机）
- 添加多 UPS 管理界面
- 添加历史数据图表
- 添加国际化支持

**规则**：增加次版本号时，补丁号归零

---

### 补丁号（PATCH）

**何时增加**：向后兼容的问题修复

**示例**：
- 修复 bug
- 改进样式或 UI 细节
- 性能优化
- 文档更新
- 依赖版本更新（安全补丁）

---

## 何时不增加版本号

以下改动通过 `latest` 滚动标签发布，不打正式版本 tag：

- CI/CD 配置调整（不影响最终包内容）
- 内部代码重构（行为不变）
- 开发依赖更新
- README 或 CONTRIBUTING 文档小改动
- 测试代码改进

---

## 发布流程

### 开发过程

1. 在 `master` 分支开发并提交改动
2. 每次 push 到 `master` 自动触发 CI 构建
3. 构建产物自动更新到 `latest` Release（滚动标签）

### 正式发布

1. 确认 `latest` Release 测试通过
2. 根据改动类型决定版本号：
   - 不兼容变更 → 增加主版本号
   - 新功能 → 增加次版本号
   - Bug 修复 → 增加补丁号
3. 更新 `package.json` 和 `openwrt/Makefile` 中的版本号
4. 创建并推送 tag：
   ```bash
   git tag -a v1.2.0 -m "feat: add NUT configuration page and UPS control"
   git push origin v1.2.0
   ```
5. CI 自动构建并创建正式 Release

---

## 版本历史

### v1.5.0 (2026-11-30)
- 新增「电源事件」：轮询 UPS 状态，断电/来电/低电量触发用户自定义 hook 脚本，支持网页编辑与语法检查
- 断电默认延迟 120s、来电 0s、脚本超时 120s；低电量可按 LB 或电量阈值（默认 20%）强制触发 on-lowbattery.sh
- 新增来电 WoL：etherwake 依赖 + wol.sh 助手，可在 on-line 脚本中唤醒远程主机
- 新增 SSH 密钥管理：网页生成 Dropbear ed25519 密钥、显示/复制公钥、上传自定义 Dropbear 私钥、删除密钥（OpenSSH 私钥需 openssh-client，当前 Dropbear 不支持）
- 事件日志 JSONL（最近 200 条）与 UI 表格
- 使用说明与默认 Linux 示例脚本（默认只写日志，避免误关机）

### v1.4.3 (2026-11-30)
- 修复切换蜂鸣器/执行 UPS 命令返回 HTTP 500：nut_credentials() 调用了定义在其后的 uci_sections()/uci_get()，ucode 不支持这种前向引用（v1.4.2 回归）；已把 UCI 辅助函数移动到 nut_credentials 之前

### v1.4.2 (2026-11-30)
- 新增「周期性电池自检（浅测）」：默认关闭、90 天周期、03:00 低负载时段检查；只允许 quick/start 浅测，deep 永不进调度；市电在线 + 电量门槛 + 超时/低压自动 stop；可「立即执行一次」
- 新增「手动电池容量评估记录」：输入负载功率/标称容量/效率，记录起止时间、电压、电量，估算输出 Wh、电池 Wh、容量 Ah 及标称达成率（估算值，非 UPS 原生容量）
- 电池测试能力检测：驱动不支持 ups.test.result 时显示“不支持上报”并给出明确提示，不再误显示“未知”；数据接口增加 test.supported / beeper.supported / statusRaw
- run_command 改为读取 nut_server 中 admin 用户的凭据，不再写死 admin/admin
- prerm 卸载时清理 USB hotplug 与周期自检服务
- 简单模式修改 UPS 名称时删除旧 section，避免残留
- 修复 ucode 正则字符类内使用 \[ \] 导致保存配置被误判为 “Invalid driver section name / Invalid upsd listen address” 的问题（v1.4.1 也存在）
- ups_monitor 配置不再作为普通文件直接安装到 /etc/config，改为仅安装默认副本并由 postinst 在缺失时创建，升级不覆盖用户设置

### v1.4.1 (2026-11-30)
- 修复安装后 `/etc/hotplug.d/usb/20-nut-ups` 里的 `$ACTION`/`$PRODUCT`/`$dev` 被 make 展开吃掉的问题（Makefile 中改用 `$$` 转义）
- 修复默认 `/etc/config/nut_server` 不生效：仅在缺少 `config driver` 段时合并默认配置，不覆盖已有配置
- 默认配置与 stock `nut-server` 的 UCI schema 对齐（`config driver` / `config upsd 'upsd'` / `config listen_address` / `config user`），保存配置时保留 `runas` 等选项
- 修复保存配置返回 502：`uci-to-nut.sh` 与 `nut-server restart` 的输出重定向到 `/dev/null`，不再污染 CGI JSON 响应
- 数据接口新增 `ups.beeper.status`、`ups.test.result`、`ups.alarm` 字段（供前端交互）
- 依赖补全 `nut-server`、`nut-upscmd`、`nut-driver-blazer_usb`；USB 设备节点（`/dev/bus/usb/...`、`/dev/hidraw*`）权限由 hotplug 脚本授予 `nut` 用户
- 控制卡片交互改进：蜂鸣器/电池测试状态总览，命令执行后轮询 NUT 并校验真实状态变化（如“蜂鸣器已切换为：已关闭”），完整电池测试二次确认
- 配置页体验：驱动中文说明、字段提示、保存确认与结果、NUT 连接状态、自动检测设备中文展示
- “更多命令”按用途分类并中文化（中文名 + 说明 + 风险徽标），危险命令二次确认；未翻译命令回退显示原始说明

### v1.1.0 (2024-11-xx)
- 将数据接口嵌入 LuCI 并增加会话保护
- 隐藏嵌入模式下的应用标题栏
- 修复包架构标记问题

### v1.0.0 (2024-11-xx)
- 初始发布
- Vue 3 SPA 仪表盘
- 实时 UPS 数据显示
- OpenWrt 包支持

---

## 常见问题

**Q: 我修复了一个小 bug，应该发新版本吗？**  
A: 如果是用户可见的问题修复，应该增加补丁号并发布。如果只是内部代码清理，可以只 push 到 `master`，通过 `latest` 发布。

**Q: 我添加了一个新功能，但同时修复了几个 bug，版本号怎么定？**  
A: 有新功能就增加次版本号。Changelog 中可以同时列出新功能和修复的 bug。

**Q: 我需要紧急修复一个安全问题，怎么办？**  
A: 立即 push 到 `master` 并打 tag 发布补丁版本，说明修复的安全问题（不要暴露漏洞细节）。
