# 开发与构建

## 技术栈

Vue 3 + TypeScript + Vite + Pinia + Tailwind CSS + ECharts。

## 本地开发

```bash
npm install
npm run dev        # http://localhost:3000/ups/
```

开发服务器把 `/cgi-bin` 代理到 `vite.config.ts` 里的 `target`（默认 `192.168.1.1`），改成你的路由器地址即可联调真实数据。真实数据接口要求 LuCI 登录会话，开发时可直接用模拟数据（`npm run dev` 下自动回退），生产构建不会。

## 前端构建

```bash
npm run build      # vue-tsc + vite build
```

产物在 `dist/`，资源路径以 `/ups/` 为基准（`vite.config.ts` 的 `base`）。

## 目录

```
openwrt/                 OpenWrt 打包文件
  Makefile               包定义（luci-app-ups-monitor），含依赖与 postinst
  files/controller/ups_monitor.uc  LuCI 接口，调用 upsc/upscmd 并读写 /etc/config/nut_server（需登录）
  files/etc/config/nut_server      默认 UCI 配置（与 stock nut-server 的 UCI schema 一致）
  files/usr/lib/nut/uci-to-nut.sh  UCI -> /var/etc/nut/*.conf 转换（stock init 脚本的兜底）
  files/view/dashboard.js          LuCI 页面，内嵌 /ups/ 面板
  files/luci-app-ups-monitor.json  LuCI 菜单/路由定义
src/                     前端源码
public/                  静态资源
```

## 本地打包

需要 OpenWrt/ImmortalWrt SDK：

```bash
npm run build
SDK=immortalwrt-sdk-x86-64_gcc-14.4.0_musl.Linux-x86_64
tar --zstd -xf "$SDK.tar.zst"
mkdir -p "${SDK#immortalwrt-sdk-}"/package/luci-app-ups-monitor   # 目录名任意
cp -r openwrt/. "${SDK#immortalwrt-sdk-}"/package/luci-app-ups-monitor/
cp -r dist "${SDK#immortalwrt-sdk-}"/package/luci-app-ups-monitor/
cd "${SDK#immortalwrt-sdk-}"
make defconfig
make package/luci-app-ups-monitor/compile V=s -j$(nproc)
```

产物在 `bin/packages/*/base/`（apk）或 `bin/packages/*/base/`（ipk）。

## 打包注意事项

- **Makefile 中的 `$$` 转义**：`postinst` 的 heredoc 里需要传给安装后 shell 的变量必须写成 `$$`（例如 `$$ACTION`、`$$PRODUCT`、`$$dev`），否则 make 会在展开 define 时把 `$A`、`$P` 当成 make 变量而吃掉，生成的热插拔脚本会变成 `[ "CTION" = "add" ]` 这样的坏脚本。修改后务必用 `make -n` 或实际安装后 `cat /etc/hotplug.d/usb/20-nut-ups` 检查。
- `postinst` 只应在没有 `config driver` 段时合并默认配置，不能覆盖用户已有的 `/etc/config/nut_server`。
- `save_config` 调用 `system()` 时必须把命令输出重定向到 `/dev/null`，否则输出会混入 CGI JSON 响应并导致 uhttpd 返回 502。

## CI 与发布

`.github/workflows/build.yml` 在每次 push 到 `master` 时构建前端、打包 apk 与 ipk，并更新 `latest` Release；推送 `v*` 标签时生成正式版本 Release。

- apk 使用 ImmortalWrt SNAPSHOT SDK（主路由为 SNAPSHOT + apk）
- ipk 使用 ImmortalWrt 24.10 SDK
- 包是纯脚本/静态资源（`PKGARCH:=all`），与目标 CPU 架构无关

## 版本号

改 `openwrt/Makefile` 里的 `PKG_VERSION` / `PKG_RELEASE`，然后打同名 tag（如 `v1.0.1`）。
