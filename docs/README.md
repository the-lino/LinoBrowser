# 文档索引与规则

## 索引

| 文档 | 内容 | 何时必读 |
| --- | --- | --- |
| [README.md](../README.md) / [README.zh-CN.md](../README.zh-CN.md) | 产品介绍、安装、快速开始 | — |
| [release-and-auto-update.md](release-and-auto-update.md) | 无签名发布、Sparkle 2 增量更新、EdDSA 密钥 | 改发布脚本、CI、Sparkle、`Info.plist`、entitlements 前 |
| [webkit-content-perf.md](webkit-content-perf.md) | WebKit 内容进程性能、滚动/内存与点击路径不变量 | 改 `WKWebView`/`BrowserPage`、`LinoBrowserScripts`、AdBlock 注入、自动填充、环境脚本、多标签内存前 |
| [app-shell-perf.md](app-shell-perf.md) | 应用壳层、SwiftUI 响应式隔离、启动预热、Launcher/历史检索与标签主链路性能不变量 | 改启动流程、`BrowserShell`/`ContentPane`、`SidebarView`/`URLBar`/`TabItem`、`TabManager`、`HistoryManager`、Launcher 搜索、`L10n`/`Theme`/Favicon 解码前 |
| [release-notes/](release-notes/) | Sparkle 更新弹窗的中英文更新说明 | 发版时 |
| `website` 分支 `README.md` | 官网源码（Astro 5）、本地预览、Cloudflare Pages 构建与 Release 自动同步 | 修改或部署官网时 |
| [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md) | 第三方许可证声明 | 新增/升级依赖时 |

## 规则

1. **放哪里**：根目录只放 `README*`、`LICENSE`、`THIRD_PARTY_NOTICES.md`；其余文档一律放 `docs/`，文件名用 `kebab-case.md`。
2. **先改再加**：同一主题只保留一篇；能补进现有文档就不新建。新增文档必须登记到上面的索引。
3. **只写代码看不出的东西**：不变量、原因、流程、排错。不写实现细节复述、过程日志、临时调研笔记（这些放 PR 描述或 commit message）。
4. **与代码同步**：改了文档描述的行为，同一个提交里更新文档；过时内容直接删，不留"已废弃"段落。
5. **双语**：只有面向用户的 README 和 release notes 维护中英双份，且两份内容必须一致；工程文档只写一份。
6. **Release notes**：命名 `release-notes/v<MARKETING_VERSION>.<lang>.html`（`en`、`zh-Hans`），CI 会自动注入 appcast。
