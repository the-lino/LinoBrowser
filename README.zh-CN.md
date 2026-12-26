<div align="center">
  <img width="128" height="128" src="assets/icon.png" alt="Lino Browser logo">
  <h1>Lino Browser</h1>
  <p><strong>面向 macOS 的原生 WebKit 浏览器——Space 隔离、按空间代理路由、扩展支持与内置 AI Agent。</strong></p>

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

---

Lino Browser 使用 **SwiftUI**、**AppKit** 与 **WebKit** 为 macOS 原生构建，不内置 Chromium 或 Electron。它在保持克制、低干扰界面的同时，让每个 **Space** 独立拥有自己的标签页、代理路由、浏览器环境、扩展与用户脚本。

## 核心特性

### Space 组织与标签页性能
- **独立 Space 隔离**：用侧边栏标签页、收藏标签、可折叠固定标签文件夹分隔工作、个人与调研场景，并支持将指定空间书签镜像到隐私窗口。
- **三态标签页冻结**：闲置标签自动深度冻结至 0% CPU 并支持瞬时恢复，提供可选内存模式、按内存容量自动回收与常驻网站白名单。
- **Omnibox 快速启动器**：融合历史记录、收藏与固定标签、自定义搜索引擎、地址建议，支持中文标题拼音搜索。

### 按 Space 独立代理与环境隔离
- **内嵌 `sing-box` 代理路由**：按 Space 独立配置 Shadowsocks、VMess、VLESS、Trojan、Hysteria2、HTTP 与 SOCKS5 节点，支持自定义节点、代理链、绕过规则与基于 Clash API 的单进程并发测速。
- **浏览器环境与指纹隔离**：按 Space 独立配置设备预设、时区、语言、字体隔离与 WebRTC 防泄露，与代理选择完全解耦，并可直接在地址栏快速切换线路。

### 扩展、用户脚本与隐私保护
- **浏览器扩展（macOS 15.4+）**：按 Space 隔离安装 Chrome、Firefox 与 Safari 扩展，支持商店链接、压缩包或从本机浏览器导入，完整支持弹窗、选项页与自定义快捷键。
- **用户脚本（Userscripts）**：支持油猴风格 `.user.js` 脚本，浏览 Greasy Fork、GitHub 或 OpenUserJS 时自动识别并一键安装或原地更新，按空间独立启用与隔离存储。
- **内置广告拦截**：基于 AdGuard / EasyList 规则的原生 WebKit 内容拦截，支持 Scriptlets 与扩展 CSS 元素隐藏。

### 内置 AI Agent（`lino-agent`）
- **CLI 与 stdio MCP 服务**：通过本地 Unix Domain Socket 让 AI 助手直接打开网页、操作表单、读取紧凑语义树、处理 iframe / 弹窗 / 文件上传并查看网络日志。
- **并发安全会话**：每个 MCP 连接与终端自动分配独立会话和标签页租约，支持临时隔离 Space 与人工接管（Handoff）。

### 原生 macOS 体验
- **系统级集成**：原生触控板手势、Touch ID 与手机扫码混合通行密钥（Passkeys）、密码管理与自动填充、页内查找、下载管理、悬浮媒体播放器与画中画。
- **数据迁移**：支持从 Chrome、Safari、Firefox 导入书签（HTML）、历史记录及浏览器数据。
- **无感增量更新**：Apple Silicon 与 Intel 均支持应用内 Sparkle 2 二进制增量更新与 EdDSA 签名校验。

## 下载与安装

前往 [GitHub Releases](https://github.com/the-lino/LinoBrowser/releases/latest) 按 Mac 芯片架构下载对应安装包：

| 架构 | 安装包 | 系统要求 |
| :--- | :--- | :--- |
| **Apple Silicon**（M 系列芯片） | `Lino-Browser-x.y.z.dmg` | macOS 15.0+ |
| **Intel**（`x86_64`） | `Lino-Browser-x.y.z-intel.dmg` | macOS 15.0+ |

1. 打开下载的 `.dmg` 镜像，将 **Lino.app** 拖入 **应用程序（Applications）** 文件夹。
2. 启动 **Lino.app**。

> [!NOTE]
> **首次打开（Gatekeeper 放行）：** 当前发布包使用本地临时签名（未经 Apple 公证），macOS 可能会拦截首次启动。任选以下一种方法放行一次即可：
> - 双击 DMG 中 `打不开？ Can't open?` 文件夹里的 **`打开 Lino · Open Lino.command`**，**或**
> - 打开 **系统设置 → 隐私与安全性**，点击 **仍要打开**，**或**
> - 在终端中运行：
>   ```bash
>   xattr -dr com.apple.quarantine "/Applications/Lino.app"
>   open "/Applications/Lino.app"
>   ```
>
> 后续版本更新将通过应用内 Sparkle 2（EdDSA 签名校验 + 增量更新）直接完成，不再触发 Gatekeeper 拦截。

## AI Agent（CLI 与 MCP）

Lino 内置 `lino-agent` 辅助工具，可用于命令行自动化或接入支持 MCP 的客户端（Claude、Codex、Cursor 等）：

```bash
# 创建 ~/.local/bin/lino-agent 软链接，并安装或更新 lino-browser 技能说明
"/Applications/Lino.app/Contents/Helpers/lino-agent" setup
```

如需通过 stdio MCP 接入，在客户端配置中指向 `lino-agent mcp`：

```json
{
  "mcpServers": {
    "lino-browser": {
      "command": "/Users/<你的用户名>/.local/bin/lino-agent",
      "args": ["mcp"]
    }
  }
}
```

完整 CLI 命令、多会话并行租约与 Space 绑定用法请参阅 [AI Agent (MCP) 文档](https://thelino.org/zh/agent/)。

## 从源码构建

### 环境要求
- macOS 15 或更高版本
- Xcode 26 或更高版本
- [Homebrew](https://brew.sh)

### 快速开始

```bash
git clone https://github.com/the-lino/LinoBrowser.git
cd LinoBrowser
./scripts/setup.sh
open Lino.xcodeproj
```

`./scripts/setup.sh` 会通过 Homebrew 安装所需构建工具（`xcodegen`、`swiftlint`、`swiftformat`、`xcbeautify`），并依据 `project.yml` 生成 `Lino.xcodeproj`。

### 常用命令

| 用途 | 命令 |
| :--- | :--- |
| 重新生成 Xcode 工程 | `xcodegen` |
| 调试构建 | `./scripts/xcbuild-debug.sh` |
| 运行单元测试 | `xcodebuild test -scheme lino -destination "platform=macOS"` |
| 无签名发布与 Sparkle 增量包 | `./scripts/build-unsigned.sh`（CI：`.github/workflows/release.yml`） |
| Developer ID 签名与公证打包 | `./scripts/build.sh`（需配置 `.env`，参见 `.env.example`） |

### 工程文档
- [docs/README.md](docs/README.md) — 文档索引与维护规则
- [docs/webkit-content-perf.md](docs/webkit-content-perf.md) — WebKit 内容进程、滚动与内存不变量
- [docs/app-shell-perf.md](docs/app-shell-perf.md) — SwiftUI 壳层隔离、冷启动预热与检索不变量
- [docs/release-and-auto-update.md](docs/release-and-auto-update.md) — 无签名发布、Sparkle 2 增量更新与 EdDSA 密钥
- 官网源码独立维护在 `website` 分支（Astro 5 静态站，由 Cloudflare Pages 构建部署）

## 参与贡献

欢迎提交问题反馈、功能建议或 Pull Request：

- **问题反馈与功能建议**：请使用 [GitHub Issues](https://github.com/the-lino/LinoBrowser/issues) 模板提交。
- **提交 PR**：修改 WebKit、应用壳层或发布流程前，请先阅读 [docs/README.md](docs/README.md) 中对应的工程不变量文档；修改 `project.yml` 后请执行 `xcodegen` 更新工程文件。

## 许可证与致谢

Lino Browser 使用 [GPL-3.0](LICENSE) 许可证。本项目是 [Ora Browser](https://github.com/the-ora/browser)（GPL-3.0）的修改版分支。第三方库与过滤规则列表遵循各自原有的开源许可证，详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

本项目认可 [Linux.do](https://linux.do/) 社区。
