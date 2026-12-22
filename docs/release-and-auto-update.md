# Lino Browser 无签名发布与 Sparkle 2 增量自动更新指南

本文档记录 `the-lino/LinoBrowser` 的自动发布、无 Apple Developer 签名（ad-hoc）运行边界、Sparkle 2 二进制增量更新（`.delta`）以及 EdDSA 密钥管理规范。**后续修改发布脚本、Sparkle 配置、`Info.plist` 或 entitlements 前请先阅读本文档。**

---

## 1. 整体架构

```
改 project.yml 版本号 → 推送 tag vX.Y.Z（或手动 workflow_dispatch）
  ↓
GitHub Actions (macos-26) [.github/workflows/release.yml]
  1. 校验 tag == v<MARKETING_VERSION>、校验 CURRENT_PROJECT_VERSION 严格大于上一版
  2. 分别以 arm64 与 x86_64（TARGET_ARCH=x86_64）运行 ./scripts/build-unsigned.sh：
     - xcodegen + xcodebuild Release（无 Apple 证书）
     - 自底向上 ad-hoc 签名（lino-agent、sing-box、Sparkle.framework、Lino.app + lino-unsigned.entitlements）
     - 打包 ULMO 压缩 DMG（Lino-Browser-X.Y.Z.dmg / Lino-Browser-X.Y.Z-intel.dmg，含首次打开引导）
     - Intel 包的 SUFeedURL 由脚本改写为 appcast-intel.xml
  3. 下载最近最多 3 个历史稳定版的同架构 DMG
  4. 用 Sparkle 2.10.1 generate_appcast 按架构分别生成：
     - 最多 3 个二进制增量补丁（*.delta；Intel 版重命名为 *-intel.delta 避免冲突）
     - 带 EdDSA 签名的 appcast.xml / appcast-intel.xml（私钥来自 GitHub Secret SPARKLE_PRIVATE_KEY）
     - 若存在 docs/release-notes/<tag>.<lang>.html，注入为多语言更新说明
  5. 发布 GitHub Release（每个架构 1 份 DMG + <=3 个 .delta + 对应 appcast）
  ↓
客户端 Sparkle 2 轮询 https://github.com/the-lino/LinoBrowser/releases/latest/download/appcast.xml（Intel 为 appcast-intel.xml）
  - 发现新版本后弹窗提示，用户点击「安装并重启」
  - 优先下载对应当前 build 号的 .delta 增量补丁（超跨度或文件被改则自动回退全量 DMG）
  - 校验 EdDSA 签名（SUPublicEDKey）→ 清除 com.apple.quarantine → 替换 Lino.app 并重启
```

---

## 2. 为什么「无签名 + Sparkle 2」可以实现后续免 Gatekeeper 更新

### 首次安装 vs 后续应用内更新

| 场景 | 是否触发 Gatekeeper | 原因与处理 |
| --- | --- | --- |
| **首次**从浏览器下载 `.dmg` | **会** | 浏览器会写入 `com.apple.quarantine` 扩展属性；DMG 内置了 `打不开？ Can't open?` 引导文件夹（执行 `xattr -dr com.apple.quarantine`）一次放行。 |
| **后续**通过 Sparkle 2 应用内更新 | **不会** | Sparkle 2 在安装阶段校验 **EdDSA 签名**（而非 Apple Developer ID 团队签名），并由 `SUFileManager` 主动递归清除新包的 `com.apple.quarantine`，重启后直接运行。 |

### 必须守住的 4 条技术不变量

1. **必须使用 `lino/Info/lino-unsigned.entitlements`（严禁在无签名包里带受限权限）**
   - `lino/Info/lino.entitlements` 包含 `com.apple.developer.web-browser` 与 `com.apple.developer.web-browser.public-key-credential`，属于 Apple 受限权限，必须绑定 Developer ID Provisioning Profile。
   - ad-hoc 签名带上受限权限会被 macOS AMFI 在启动瞬间直接强杀（`EXC_CRASH / Code Signature Invalid`）。
   - 无签名构建统一使用 `scripts/build-unsigned.sh` + `lino/Info/lino-unsigned.entitlements`；原 `scripts/build.sh` 与 `lino/Info/lino.entitlements` 完整保留，供未来接入付费 Developer ID 时使用。
2. **必须自底向上 ad-hoc 签名整个 App（不能完全不签名）**
   - Sparkle 2（`SUUpdateValidator.m`）不允许从“有签名”退化到“完全无签名”，最低要求是有效的 ad-hoc 签名（`codesign --force --sign - --timestamp=none`），且嵌套的 `lino-agent`、`sing-box`、`Sparkle.framework` 及其内部 `XPCServices`、`Updater.app`、`Autoupdate` 全部都要签好，最后通过 `codesign --verify --deep --strict`。
3. **非沙盒应用不要开启 `SUEnableInstallerLauncherService`**
   - Lino 的 `com.apple.security.app-sandbox` 为 `false`。Sparkle 源码（`SPUInstallerDriver.m`）明确说明非沙盒应用应移除 `SUEnableInstallerLauncherService`，否则强行启用 XPC Launcher 反而容易在 ad-hoc 环境下出现连接安装器失败。
4. **`SUFeedURL` 与 `SUPublicEDKey` 只在 `project.yml` 维护（单一真相源）**
   - `UpdateService.swift` 不再硬编码覆盖 `feedURLString(for:)`，Sparkle 直接读取 `Info.plist` 中的 `SUFeedURL`：
     `https://github.com/the-lino/LinoBrowser/releases/latest/download/appcast.xml`
   - 唯一例外：`build-unsigned.sh` 在 `TARGET_ARCH=x86_64` 时把产物的 `SUFeedURL` 改写为 `appcast-intel.xml`。
   - 切勿在后续版本中删除 `SUPublicEDKey`，Sparkle 会拒绝“移除公钥”的更新包。

---

## 3. 增量更新（`.delta`）工作原理与体积说明

- Lino 内置的 `lino/Resources/bin/sing-box` 单独就约 36 MB，加上 `Sparkle.framework` 与资源文件，完整 DMG 体积较大；而普通版本迭代通常只修改了主二进制 `Lino`。
- CI 在每次发版时会自动从 GitHub Releases 下载最近最多 **3 个** 历史稳定版 DMG（`MAX_DELTAS=3`），交给 Sparkle `generate_appcast --maximum-deltas 3` 与新 DMG 做二进制差分，产出 `Lino<新Build>-<旧Build>.delta`。
- **用户端**：Sparkle 看到 `appcast.xml` 中的 `<sparkle:deltas>` 后，若当前 `CFBundleVersion` 匹配某个 `sparkle:deltaFrom`，**只下载该 `.delta` 补丁**（通常仅几 MB）并在本地基于现有 `Lino.app` 合成新版本。
- **为什么 Release 里仍然有 1 份全量 `.dmg`**：
  1. 新用户首次安装必须下载完整安装包；
  2. 跨超过 3 个版本的老用户，或本地 `Lino.app` 文件曾被改动导致补丁校验失败时，Sparkle 会**自动无缝回退**下载全量 `.dmg`；
  3. 下一次 CI 发版需要拉取上一版的全量 `.dmg` 来计算新的 `.delta`。

---

## 4. 标准发版流程

### 方式 A：推 Tag 自动发版（推荐）

1. 修改 `project.yml` 中的两个字段（**两者都必须更新**）：
   - `MARKETING_VERSION`：对外语义版本号，例如 `1.0.1`
   - `CURRENT_PROJECT_VERSION`：**必须严格单调递增**（例如 `106` → `107`）。Sparkle 2 靠 `CFBundleVersion`（即此字段）判断新旧版本；若未递增，CI 会在构建前直接报错拦截。
   - （可选）新增 `docs/release-notes/v<MARKETING_VERSION>.en.html` 与 `docs/release-notes/v<MARKETING_VERSION>.zh-Hans.html`，CI 会自动将其注入 `appcast.xml` / `appcast-intel.xml` 的 `<description xml:lang="...">`，在 Sparkle 更新弹窗中按系统语言展示中英文更新概要。
2. 同步 Xcode 工程与 `Info.plist`：
   ```bash
   xcodegen
   ```
3. 提交、打 Tag 并推送到 `the-lino/LinoBrowser`（假设对应 remote 为 `lino`；**切勿使用 `--tags`**，避免将本地历史遗留标签一并推上远端触发多次 CI）：
   ```bash
   git add project.yml lino/Info/Info.plist
   git commit -m "chore(release): bump version to 1.0.1 (107)"
   git tag v1.0.1
  git push origin main
  git push origin v1.0.1
   ```
4. 前往 GitHub Actions 查看 **Release (Unsigned + Sparkle 2 Delta)** 工作流完成，检查 Release 页面已生成：
   - `Lino-Browser-1.0.1.dmg` / `Lino-Browser-1.0.1-intel.dmg`
   - `Lino107-*.delta` / `Lino107-*-intel.delta`（从第 2 个正式版开始出现，每个架构最多 3 个）
   - `appcast.xml` / `appcast-intel.xml`

### 方式 B：GitHub 网页手动触发

在仓库 **Actions → Release (Unsigned + Sparkle 2 Delta) → Run workflow** 中运行：
- `tag_name` 留空时默认取 `v<MARKETING_VERSION>`（必须与当前分支 `project.yml` 一致）。
- 勾选 `prerelease` 可发布预发布版：预发布版**不会**更新 `/releases/latest/download/appcast.xml`，不影响稳定版用户。

---

## 5. EdDSA 密钥管理与轮换规范

- **公钥（公开，已入库）**：写在 `project.yml`（`targets.lino.info.properties.SUPublicEDKey`）并经 `xcodegen` 生成到 `lino/Info/Info.plist`。
- **私钥（机密，绝不入库）**：
  - 本地保存在 macOS Keychain（服务 `https://sparkle-project.org`，账号 `lino-sparkle-ed25519`）。
  - CI 保存在仓库 Actions Secret：`SPARKLE_PRIVATE_KEY`。
- **强烈建议离线备份私钥**（例如存进 1Password / 加密密码库），避免重装系统后丢失：
  ```bash
  # 导出到临时文件备份（用完立刻安全删除）
  /path/to/Sparkle/bin/generate_keys --account lino-sparkle-ed25519 -x /tmp/sparkle_ed25519_backup.txt
  # 导入到新机器 Keychain
  /path/to/Sparkle/bin/generate_keys --account lino-sparkle-ed25519 -f /tmp/sparkle_ed25519_backup.txt
  # 更新 GitHub Secret
  gh secret set SPARKLE_PRIVATE_KEY -R the-lino/LinoBrowser < /tmp/sparkle_ed25519_backup.txt
  ```
- **千万不要随意重新生成密钥！** 已安装旧版应用的用户只信任旧公钥；如果私钥泄露或必须轮换，必须走 Sparkle 2 的 **密钥迁移过渡**：
  1. 先发一个过渡版本（仍用**旧私钥**签名），在其 `Info.plist` 中同时配置新公钥 `SUPublicEDKey` 与包含新旧两把公钥的 `SUPublicEDKeyChain`；
  2. 等旧版本用户升级到过渡版本后，后续版本再切换为**新私钥**签名（可参考 `SUPublicEDKeyChain` 文档）。

---

## 6. 本地验证与故障排查

### 本地复现 CI 无签名打包

```bash
# 完整构建并生成 DMG（加 DMG_SKIP_FINDER_LAYOUT=1 可模拟无界面 CI）
./scripts/build-unsigned.sh

# 核对签名与权限（确认不含 com.apple.developer.web-browser）
codesign --verify --deep --strict --verbose=2 build/Lino.app
codesign -d --entitlements - build/Lino.app

# 核对 Info.plist 关键字段
plutil -p build/Lino.app/Contents/Info.plist | grep -E "CFBundleShortVersionString|CFBundleVersion|SUFeedURL|SUPublicEDKey|SUEnable"
```

### 排查客户端更新失败

查看系统日志中的 Sparkle 详细报错：
```bash
log show --predicate 'subsystem == "org.sparkle-project.Sparkle" OR subsystem == "com.linobrowser.lino"' --last 10m --info --debug
```

| 现象 / 报错 | 常见原因 | 排查与修复 |
| --- | --- | --- |
| 启动瞬间闪退 `Code Signature Invalid` | 误用了 `lino.entitlements`（含受限 `web-browser` 权限）做 ad-hoc 签名 | 检查 `codesign -d --entitlements -`，确认使用 `scripts/build-unsigned.sh` + `lino-unsigned.entitlements` |
| `An error occurred while connecting to the installer` | 非沙盒应用误开了 `SUEnableInstallerLauncherService` | 确认 `Info.plist` 中没有 `SUEnableInstallerLauncherService` |
| `The update is improperly signed and could not be validated` | `SPARKLE_PRIVATE_KEY` 与应用内 `SUPublicEDKey` 不匹配 | 用 `generate_keys --account lino-sparkle-ed25519 -p` 核对公钥与 `Info.plist`、`appcast.xml` 签名 |
| 客户端查不到新版本 | `CURRENT_PROJECT_VERSION` 未递增，或发布成了 `prerelease` | 核对 `releases/latest/download/appcast.xml` 中的 `sparkle:version` 严格大于当前 App 的 `CFBundleVersion` |
| 客户端跳过 `.delta` 直接下全量 | 跨度超过 3 个版本、首版无历史包、或本地 `Lino.app` 被改动过 | 属正常兜底行为；可查看 Release 资产确认对应 `Lino<new>-<old>.delta` 是否存在 |
