<div align="center">
  <img width="128" height="128" src="assets/icon.png" alt="Lino Browser logo">
  <h1>Lino Browser</h1>
  <p><strong>原生 macOS WebKit 指纹浏览器。</strong></p>

  <p>
    <a href="https://thelino.org/zh/">官方网站</a>
    ·
    <a href="https://thelino.org/zh/docs/">文档</a>
    ·
    <a href="https://thelino.org/zh/agent/">AI Agent (MCP)</a>
    ·
    <a href="https://github.com/the-lino/LinoBrowser/releases/latest">版本发布</a>
    ·
    <a href="README.md">English</a>
  </p>

  <p>
    <a href="https://github.com/the-lino/LinoBrowser/releases/latest"><img src="https://img.shields.io/github/v/release/the-lino/LinoBrowser?style=flat-square&label=Release&color=2ea44f" alt="最新版本"></a>
    <a href="https://github.com/the-lino/LinoBrowser/releases"><img src="https://img.shields.io/github/downloads/the-lino/LinoBrowser/total?style=flat-square&label=Downloads&color=0969da" alt="总下载量"></a>
    <img src="https://img.shields.io/badge/macOS-15%2B%20(Apple%20Silicon%20%26%20Intel)-0969da?style=flat-square" alt="macOS 15+">
    <img src="https://img.shields.io/badge/Swift-5.9-f05138?style=flat-square" alt="Swift 5.9">
    <a href="LICENSE"><img src="https://img.shields.io/github/license/the-lino/LinoBrowser?style=flat-square&color=2ea44f" alt="GPL-3.0 许可证"></a>
  </p>
</div>

Lino 使用 Swift 与 WebKit 为 macOS 原生构建，不套壳 Chromium 或 Electron，无需账号。

## 主要功能

- 内置指纹浏览器，搭配清爽侧边栏、收藏夹与文件夹
- 支持 2–4 个标签页自由分屏（分栏、分行或网格）
- 闲置标签自动冻结至 0% CPU，切回即用
- 支持 Chrome / Firefox / Safari 扩展（macOS 15.4+）、用户脚本与内置去广告
- 原生快速启动器，统一搜索标签页、书签、历史与拼音
- Touch ID 通行密钥、密码填充、一键导入与画中画
- 可选 `lino-agent` CLI 与本地 MCP 服务（[文档](https://thelino.org/zh/agent/)）
- Apple Silicon 与 Intel 双架构应用内自动更新

## 下载与安装

1. 前往 [GitHub Releases](https://github.com/the-lino/LinoBrowser/releases/latest) 按芯片架构下载对应安装包：
   - **Apple Silicon（M 系列芯片）：** `Lino-Browser-x.y.z.dmg`
   - **Intel（`x86_64`）：** `Lino-Browser-x.y.z-intel.dmg`
2. 打开 DMG，将 **Lino.app** 拖入 **应用程序（Applications）** 文件夹。
3. **首次打开（Gatekeeper 放行）：** 当前发布包使用本地临时签名（未经 Apple 公证），任选以下一种方法放行一次即可：
   - 双击 DMG 中 `打不开？ Can't open?` 文件夹里的 **`打开 Lino · Open Lino.command`**，或
   - 打开 **系统设置 → 隐私与安全性**，点击 **仍要打开**，或
   - 在终端中运行：
     ```bash
     xattr -dr com.apple.quarantine "/Applications/Lino.app"
     open "/Applications/Lino.app"
     ```
4. 后续版本更新将通过应用内 Sparkle 2 直接完成，不再触发 Gatekeeper 拦截。

## 快速开始

需要 macOS 15+、Xcode 26+ 与 [Homebrew](https://brew.sh)：

```bash
git clone https://github.com/the-lino/LinoBrowser.git
cd LinoBrowser
./scripts/setup.sh
open Lino.xcodeproj
```

`./scripts/setup.sh` 会通过 Homebrew 安装所需构建工具，并依据 `project.yml` 生成 `Lino.xcodeproj`。

## 开发

- 修改 `project.yml` 后重新生成工程：`xcodegen`
- 调试构建：`./scripts/xcbuild-debug.sh`
- 运行单元测试：`xcodebuild test -scheme lino -destination "platform=macOS"`
- 无签名发布与 Sparkle 2 增量包：`./scripts/build-unsigned.sh`（CI：`.github/workflows/release.yml`）
- Developer ID 签名与公证打包：`./scripts/build.sh`（需配置 `.env`，参见 `.env.example`）
- AI Agent CLI/MCP 初始化：`"/Applications/Lino.app/Contents/Helpers/lino-agent" setup`（[文档](https://thelino.org/zh/agent/)）
- 官网源码独立维护在 `website` 分支（Astro 5 静态站，由 Cloudflare Pages 构建部署）
- 工程文档、架构与仓库规范：[docs/README.md](docs/README.md)、[docs/architecture.md](docs/architecture.md)、[AGENTS.md](AGENTS.md)

## 许可证

Lino Browser 使用 [GPL-3.0](LICENSE) 许可证。本项目是 [Ora Browser](https://github.com/the-ora/browser)（GPL-3.0）的修改版分支。第三方库遵循各自原有的开源许可证，详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

本项目认可 [Linux.do](https://linux.do/) 社区。
