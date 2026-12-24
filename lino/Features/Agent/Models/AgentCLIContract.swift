import Foundation

/// Shared version, skill prompt, and installation contract between Lino.app and the `lino-agent` CLI.
enum AgentCLIContract {
    static let cliVersion = "2.2"
    static let protocolVersion = 2

    static let skillPrompt = """
    ---
    name: lino-browser
    description: Control Lino Browser via `lino-agent` v2.2 (parallel-safe, compact semantic tree, low-token, Space-isolated). Trigger whenever the user asks to open, browse, click, fill, read, inspect, or automate web pages in Lino.
    ---

    # Lino Browser (`lino-agent` v2.2)
    Use `~/.local/bin/lino-agent` (or `lino-agent` if in PATH).
    1. **Parallel-safe sessions**: Each MCP connection and terminal gets its own session & tab leases automatically. For parallel subagents sharing one shell, run `export LINO_SESSION=$(lino-agent session new)` per worker (and `lino-agent session close` when done). Pass `--takeover` only if you intentionally need to take a `TAB_LOCKED` tab.
    2. **Space**: If a command returns `SPACE_REQUIRED`, ask the user which Space to use, then run `lino-agent space bind "<name>"`. Use `lino-agent space create "<name>" --ephemeral` for isolated scratch cookies and `lino-agent space close` to clean it up.
    3. **Navigate + Semantic Snapshot**: `lino-agent open <url>` (or `goto <url>`) opens a dedicated leased tab and returns a compact semantic tree with stable `@eN` refs + inline context. Use `--read`, `--lite`, `--detail interactive|full`, `--scope <css|ref>`, or `--out /tmp/...` (file writes/uploads are strictly restricted to `/tmp` and `~/Downloads`).
    4. **Act in batches**: `lino-agent batch '[{"op":"fill","ref":"e2","text":"..."},{"op":"click","ref":"e3"}]'` — returns incremental diff, supports ordered `frame`/`dialog`/`upload` steps, `lino-agent upload <ref> /tmp/file`, `type` (`--delay`), `drag`, `rightclick`, `click-xy`, `press "Meta+a"`, and inner scroll containers.
    5. **Smart Waits & Inspect**: `lino-agent wait network_idle|hidden|text_gone|url|fn|<ms> [arg]`; `lino-agent get <ref>`; `lino-agent find role button --name "Submit" --click`; `lino-agent screenshot --annotate|--scope <ref>|--full-page`; `lino-agent downloads`; `lino-agent viewport mobile|desktop|WxH`; `lino-agent eval '<js>'`.
    6. **Iframes, Dialogs, Logs & Handoff**: `lino-agent frames` + `frame f1`; `lino-agent dialog accept|dismiss`; `lino-agent logs --kind network --level error`; `lino-agent handoff "Please solve CAPTCHA/2FA"` to bring Lino forward and ask the user to take over.
    """

    static let clientSkillDirs: [(detectDir: String, skillsRootRelPath: String)] = [
        (".claude", ".claude/skills"),
        (".codex", ".codex/skills"),
        (".cursor", ".cursor/skills"),
        (".gemini/antigravity", ".gemini/antigravity/skills"),
        (".openclaw", ".openclaw/skills")
    ]

    static let legacySkillNames = ["llino-browser", "vellum-browser"]
    static let legacyCLINames = ["llino-agent", "vellum-agent"]

    static func bundledHelperPath(bundleURL: URL = Bundle.main.bundleURL) -> String {
        let bundled = bundleURL
            .appendingPathComponent("Contents/Helpers/lino-agent")
            .path
        if FileManager.default.fileExists(atPath: bundled) {
            return bundled
        }
        return "/Applications/Lino.app/Contents/Helpers/lino-agent"
    }

    static func updateCommand(helperPath: String = bundledHelperPath()) -> String {
        "\"\(helperPath)\" setup"
    }

    static func outdatedCLIMessage(helperPath: String = bundledHelperPath()) -> String {
        "Your lino-agent CLI is outdated and incompatible with this version of Lino Browser (requires CLI v\(cliVersion)+, protocol \(protocolVersion)). Please update it first by running: \(updateCommand(helperPath: helperPath)) — this updates ~/.local/bin/lino-agent and refreshes your lino-browser SKILL.md — then retry."
    }

    /// Installs or overwrites `lino-browser/SKILL.md` across universal `~/.agents/skills` and detected
    /// client directories, and removes stale legacy `llino-browser` / `vellum-browser` skill folders.
    @discardableResult
    static func installOrUpdateSkills(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> (installed: [String], removedLegacy: [String]) {
        let fm = FileManager.default
        var roots: [URL] = [home.appendingPathComponent(".agents/skills", isDirectory: true)]

        for candidate in clientSkillDirs {
            let probe = home.appendingPathComponent(candidate.detectDir)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: probe.path, isDirectory: &isDir), isDir.boolValue {
                roots.append(home.appendingPathComponent(candidate.skillsRootRelPath, isDirectory: true))
            }
        }

        // Also update ~/.gemini/config/skills/lino-browser if already present
        let geminiConfigSkill = home.appendingPathComponent(".gemini/config/skills/lino-browser/SKILL.md")
        if fm.fileExists(atPath: geminiConfigSkill.path) {
            roots.append(home.appendingPathComponent(".gemini/config/skills", isDirectory: true))
        }

        let content = skillPrompt + "\n"
        var installed: [String] = []
        var removedLegacy: [String] = []

        for root in roots {
            let target = root.appendingPathComponent("lino-browser/SKILL.md")
            do {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try content.write(to: target, atomically: true, encoding: .utf8)
                installed.append(target.path.replacingOccurrences(of: home.path, with: "~"))
            } catch {
                // Non-fatal for secondary client directories
            }

            for legacyName in legacySkillNames {
                let legacyDir = root.appendingPathComponent(legacyName, isDirectory: true)
                if fm.fileExists(atPath: legacyDir.path) {
                    if (try? fm.removeItem(at: legacyDir)) != nil {
                        removedLegacy.append(legacyDir.path.replacingOccurrences(of: home.path, with: "~"))
                    }
                }
            }
        }

        return (installed, removedLegacy)
    }

    /// Silently refreshes any already-installed `lino-browser/SKILL.md` files on app launch
    /// (e.g., after an in-place Sparkle update) without creating new files in unused directories.
    @discardableResult
    static func syncExistingSkillsIfNeeded(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String] {
        let fm = FileManager.default
        var roots: [URL] = [
            home.appendingPathComponent(".agents/skills", isDirectory: true),
            home.appendingPathComponent(".gemini/config/skills", isDirectory: true)
        ]
        for candidate in clientSkillDirs {
            roots.append(home.appendingPathComponent(candidate.skillsRootRelPath, isDirectory: true))
        }

        let expected = skillPrompt + "\n"
        var updated: [String] = []

        for root in roots {
            let target = root.appendingPathComponent("lino-browser/SKILL.md")
            guard fm.fileExists(atPath: target.path),
                  let current = try? String(contentsOf: target, encoding: .utf8),
                  current.contains("name: lino-browser")
            else {
                continue
            }
            if current != expected {
                if (try? expected.write(to: target, atomically: true, encoding: .utf8)) != nil {
                    updated.append(target.path.replacingOccurrences(of: home.path, with: "~"))
                }
            }
        }
        return updated
    }
}
