<div align="center">
  <img width="150" height="150" src="/assets/icon.png" alt="Lino Browser logo">
  <h1>Lino Browser</h1>
  <p>面向 macOS 的原生 WebKit 浏览器。</p>
  <p>
    <a href="https://thelino.org/zh/">官方网站</a>
    ·
    <a href="https://thelino.org/zh/docs/">文档</a>
    ·
    <a href="https://thelino.org/zh/agent/">AI Agent (MCP)</a>
    ·
    <a href="README.md">English</a>
    ·
    <a href="README.zh-CN.md">简体中文</a>
  </p>
</div>
<br/>
<p align="center">
  <a href="https://github.com/the-lino/LinoBrowser/releases/latest"><img src="https://badgen.net/badge/Release/v1.4.0/brightgreen" alt="Release v1.4.0"></a>
  <a href="https://www.apple.com/macos/"><img src="https://badgen.net/badge/macOS/15+/blue" alt="macOS 15+"></a>
  <a href="https://developer.apple.com/xcode/"><img src="https://badgen.net/badge/Xcode/26+/blue" alt="Xcode 26+"></a>
  <a href="https://swift.org"><img src="https://badgen.net/badge/Swift/5.9/orange" alt="Swift 5.9"></a>
  <a href="LICENSE"><img src="https://badgen.net/badge/License/GPL-3.0/green" alt="GPL-3.0"></a>
</p>

## 概述

Lino Browser 是一款使用 SwiftUI、AppKit 和 WebKit 构建的 macOS 浏览器。项目目标是提供原生、低干扰的浏览体验，不额外堆叠不必要的产品功能。

- 官网：[Lino Browser（thelino.org）](https://thelino.org)
- 下载：[最新正式版（DMG）](https://github.com/the-lino/LinoBrowser/releases/latest)
- 仓库：[the-lino/LinoBrowser](https://github.com/the-lino/LinoBrowser)
- 组织：[the-lino](https://github.com/the-lino)
- 当前版本：`1.4.0`
- 平台：macOS 15 及以上（支持 Apple Silicon 与 Intel）

## 下载与安装

1. 前往 [GitHub Releases](https://github.com/the-lino/LinoBrowser/releases/latest) 按芯片架构下载对应安装包：
   - **Apple Silicon（M 系列芯片）：** `Lino-Browser-x.y.z.dmg`
   - **Intel（`x86_64`）：** `Lino-Browser-x.y.z-intel.dmg`
2. 打开 DMG，将 **Lino.app** 拖入 **应用程序（Applications）** 文件夹。
3. **首次打开（Gatekeeper 放行）：** 当前安装包使用本地临时签名（未经过 Apple 公证），macOS 可能会拦截首次启动。任选以下一种方法放行一次即可：
   - 双击 DMG 中 `打不开？ Can't open?` 文件夹里的 **`打开 Lino · Open Lino.command`**，或
   - 打开 **系统设置 → 隐私与安全性**，点击 **仍要打开**，或
   - 在终端中运行：
     ```bash
     xattr -dr com.apple.quarantine "/Applications/Lino.app"
     open "/Applications/Lino.app"
     ```
4. 后续版本更新（Apple Silicon 与 Intel 均支持）可通过应用内 Sparkle 2（EdDSA 签名校验 + 增量更新）直接完成，不再触发 Gatekeeper 拦截。

## 亮点

- 原生 macOS 界面（SwiftUI + AppKit）与基于 WebKit 的浏览体验
- Space 隔离、侧边栏标签页、收藏标签与固定标签
- 按 Space 独立配置内置代理 / 隧道（内嵌 `sing-box`，支持 Shadowsocks、VMess、VLESS、Trojan、Hysteria2、HTTP/SOCKS5、自定义节点、代理链与绕过规则）
- 按 Space 独立配置浏览器环境与指纹隔离（设备预设、时区、语言、字体隔离与 WebRTC 防泄露，与代理选择解耦）
- 内置广告拦截与隐私保护（AdGuard / EasyList 规则、Scriptlets 与元素隐藏）
- 内置 AI Agent 浏览器控制接口（`lino-agent` CLI 与 stdio MCP 服务）
- 搜索引擎自定义、地址建议与快速启动器
- 书签、历史记录与主流浏览器数据导入
- 下载管理、页内查找、原生通行密钥（Touch ID 与手机扫码混合传输）、密码管理与自动填充
- 媒体播放、悬浮播放器、画中画与按内存大小自动回收后台标签页
- 应用内 Sparkle 2 EdDSA 签名校验与二进制增量自动更新

## 快速开始

```bash
git clone https://github.com/the-lino/LinoBrowser.git
cd LinoBrowser
./scripts/setup.sh
open Lino.xcodeproj
```

安装脚本会通过 Homebrew 安装所需构建工具，并重新生成 Xcode 工程。

## 开发

- 主应用 target：`lino`
- 工程配置由 `project.yml` 中的 `XcodeGen` 管理
- 修改配置后，使用 `xcodegen` 重新生成工程
- 调试构建可使用 `./scripts/xcbuild-debug.sh`
- 在 Xcode 中通过 `Product > Test` 运行测试，或使用 `xcodebuild test -scheme lino -destination "platform=macOS"`
- 无签名（ad-hoc）自动发布与 Sparkle 2 增量更新通过 GitHub Actions（`.github/workflows/release.yml`）及 `./scripts/build-unsigned.sh` 完成，详见 [docs/release-and-auto-update.md](docs/release-and-auto-update.md)。
- Apple Developer ID 签名与公证打包使用 `./scripts/build.sh`，需要 `.env` 中的本地签名配置。参见 `.env.example`。
- 官网源码独立维护在 `website` 分支（Astro 5 静态站，由 Cloudflare Pages 构建部署）
- 工程文档索引与文档规则：[docs/README.md](docs/README.md)

## 许可证

Lino Browser 使用 [GPL-3.0](LICENSE) 许可证。本项目是 [Ora Browser](https://github.com/the-ora/browser)（GPL-3.0）的修改版分支。项目使用的第三方库遵循各自的开源许可证。参见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

本项目认可 [Linux.do](https://linux.do/) 社区。
