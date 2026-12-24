import Foundation

@MainActor
final class AgentMCPHandler {
    static let shared = AgentMCPHandler()

    private init() {}

    func handleJSONRPC(
        _ request: [String: Any],
        defaultSessionID: String? = nil,
        defaultClientName: String? = nil,
        onClientIdentify: ((String) -> Void)? = nil
    ) async -> [String: Any]? {
        let id = request["id"]
        guard let method = request["method"] as? String else {
            return makeError(id: id, code: -32600, message: "Invalid Request")
        }

        if method.hasPrefix("notifications/") || id == nil {
            return nil
        }

        switch method {
        case "initialize":
            if let params = request["params"] as? [String: Any],
               let clientInfo = params["clientInfo"] as? [String: Any],
               let rawName = clientInfo["name"] as? String,
               !rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                onClientIdentify?(rawName)
            }
            return makeResult(id: id, result: [
                "protocolVersion": "2025-03-26",
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "lino-browser", "version": "2.2.0"]
            ])

        case "ping":
            return makeResult(id: id, result: [:])

        case "tools/list":
            return makeResult(id: id, result: ["tools": Self.toolDefinitions])

        case "tools/call":
            guard let params = request["params"] as? [String: Any],
                  let toolName = params["name"] as? String
            else {
                return makeError(id: id, code: -32602, message: "Missing tool name")
            }
            var args = (params["arguments"] as? [String: Any]) ?? [:]
            if let defaultSessionID, (args["session_id"] as? String)?.isEmpty ?? true {
                args["session_id"] = defaultSessionID
            }
            if let defaultClientName, (args["client"] as? String)?.isEmpty ?? true {
                args["client"] = defaultClientName
            }
            let result = await executeTool(name: toolName, arguments: args)
            return makeResult(id: id, result: result)

        default:
            return makeError(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func executeTool(name: String, arguments: [String: Any]) async -> [String: Any] {
        let rpcMethod: String
        var params = arguments

        switch name {
        case "browser_space":
            let action = (arguments["action"] as? String) ?? "list"
            rpcMethod = "space.\(action)"

        case "browser_tab":
            let action = (arguments["action"] as? String) ?? "list"
            rpcMethod = "tab.\(action)"

        case "browser_nav":
            let action = (arguments["action"] as? String) ?? "goto"
            rpcMethod = "nav.\(action)"

        case "browser_snapshot":
            let isDiff = (arguments["diff"] as? Bool) ?? false
            rpcMethod = isDiff ? "snapshot.diff" : "snapshot.capture"

        case "browser_act":
            rpcMethod = "act.run"

        case "browser_inspect":
            let mode = (arguments["mode"] as? String) ?? "read"
            switch mode {
            case "read": rpcMethod = "inspect.read"
            case "screenshot": rpcMethod = "inspect.screenshot"
            case "find": rpcMethod = "inspect.find"
            case "get": rpcMethod = "inspect.get"
            case "frames": rpcMethod = "frame.list"
            case "logs": rpcMethod = "inspect.logs"
            case "downloads": rpcMethod = "inspect.downloads"
            case "dialog": rpcMethod = "dialog.handle"
            default:
                return [
                    "isError": true,
                    "content": [["type": "text", "text": "Unknown inspect mode: \(mode)"]]
                ]
            }

        case "browser_eval":
            rpcMethod = "eval"

        default:
            if name.hasPrefix("lino_") {
                let cmd = AgentCLIContract.updateCommand()
                return [
                    "isError": true,
                    "content": [[
                        "type": "text",
                        "text": "[CLI_OUTDATED] Tool '\(name)' is from Lino Browser MCP v1 and has been replaced in v\(AgentCLIContract.cliVersion) by: browser_space, browser_tab, browser_nav, browser_snapshot, browser_act, browser_inspect, browser_eval. Refresh your MCP tool list and run \(cmd) to update your lino-browser SKILL.md."
                    ]]
                ]
            }
            return [
                "isError": true,
                "content": [["type": "text", "text": "Unknown tool: \(name)"]]
            ]
        }

        if params["client"] == nil {
            params["client"] = "mcp"
        }

        let response = await AgentBrowserCoordinator.shared.handleRPC(method: rpcMethod, params: params)
        let ok = (response["ok"] as? Bool) ?? false

        if !ok {
            let code = (response["code"] as? String) ?? "ERROR"
            let message = (response["message"] as? String) ?? "Unknown error"
            var text = "[\(code)] \(message)"
            if let spaces = response["spaces"] as? [[String: Any]], !spaces.isEmpty {
                let spaceLines = spaces.map { s in
                    let emoji = s["emoji"] as? String ?? ""
                    let sname = s["name"] as? String ?? ""
                    let sid = s["id"] as? String ?? ""
                    let tabs = s["tabs"] as? Int ?? 0
                    return "- \(emoji) \(sname) (id: \(sid), tabs: \(tabs))"
                }.joined(separator: "\n")
                text += "\nAvailable Spaces:\n\(spaceLines)"
            } else if let extra = response["text"] as? String, !extra.isEmpty {
                text = extra
            }
            return [
                "isError": true,
                "content": [["type": "text", "text": text]]
            ]
        }

        if let base64 = response["base64"] as? String,
           let mime = response["mime"] as? String
        {
            let summary = (response["text"] as? String) ?? "Screenshot captured"
            return [
                "content": [
                    ["type": "text", "text": summary],
                    ["type": "image", "data": base64, "mimeType": mime]
                ]
            ]
        }

        let text = (response["text"] as? String) ?? "ok"
        return [
            "content": [["type": "text", "text": text]]
        ]
    }

    private func makeResult(id: Any?, result: Any) -> [String: Any] {
        var dict: [String: Any] = ["jsonrpc": "2.0", "result": result]
        dict["id"] = id ?? NSNull()
        return dict
    }

    private func makeError(id: Any?, code: Int, message: String) -> [String: Any] {
        var dict: [String: Any] = [
            "jsonrpc": "2.0",
            "error": ["code": code, "message": message]
        ]
        dict["id"] = id ?? NSNull()
        return dict
    }

    // Compact 7-tool v2.2 surface (~780 tokens total, parallel-safe, zero schema drift)
    static let toolDefinitions: [[String: Any]] = [
        [
            "name": "browser_space",
            "description": "List, bind, create, or close ephemeral Lino Spaces (isolated cookies/proxy). Call when SPACE_REQUIRED.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "action": ["type": "string", "enum": ["list", "bind", "create", "close"]],
                    "space": ["type": "string"],
                    "name": ["type": "string"],
                    "emoji": ["type": "string"],
                    "ephemeral": ["type": "boolean"],
                    "session_id": ["type": "string"]
                ],
                "required": ["action"]
            ]
        ],
        [
            "name": "browser_tab",
            "description": "Manage tabs in bound Space (parallel-safe via per-session tab leases). Supports handoff (CAPTCHA/2FA) and offscreen viewport emulation.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "action": ["type": "string", "enum": ["list", "open", "close", "switch", "focus", "lite", "handoff", "viewport"]],
                    "tab_id": ["type": "string"],
                    "url": ["type": "string"],
                    "reason": ["type": "string"],
                    "preset": ["type": "string", "enum": ["mobile", "tablet", "desktop"]],
                    "width": ["type": "integer"],
                    "height": ["type": "integer"],
                    "lite": ["type": "boolean"],
                    "focus": ["type": "boolean"],
                    "enabled": ["type": "boolean"],
                    "takeover": ["type": "boolean"],
                    "until": ["type": "string", "enum": ["ready", "load", "idle", "network_idle"]],
                    "observe": ["type": "string", "enum": ["snapshot", "read", "none"]],
                    "timeout_ms": ["type": "integer"],
                    "session_id": ["type": "string"]
                ],
                "required": ["action"]
            ]
        ],
        [
            "name": "browser_nav",
            "description": "Navigate or wait on session tab (auto-opens fresh tab if session owns none); returns compact semantic snapshot by default.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "action": ["type": "string", "enum": ["goto", "back", "forward", "reload", "wait"]],
                    "url": ["type": "string"],
                    "until": ["type": "string", "enum": ["ready", "load", "idle", "network_idle", "selector", "hidden", "text", "text_gone", "url", "fn", "ms"]],
                    "selector": ["type": "string"],
                    "text": ["type": "string"],
                    "expression": ["type": "string"],
                    "ms": ["type": "integer"],
                    "observe": ["type": "string", "enum": ["snapshot", "read", "none"]],
                    "timeout_ms": ["type": "integer"],
                    "frame": ["type": "string"],
                    "tab_id": ["type": "string"],
                    "takeover": ["type": "boolean"],
                    "session_id": ["type": "string"]
                ],
                "required": ["action"]
            ]
        ],
        [
            "name": "browser_snapshot",
            "description": "Capture compact semantic tree with stable @eN refs and inline context (or incremental diff=true). Use out to save giant pages to file.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "detail": ["type": "string", "enum": ["compact", "interactive", "full"]],
                    "diff": ["type": "boolean"],
                    "viewport": ["type": "boolean"],
                    "scope": ["type": "string"],
                    "depth": ["type": "integer"],
                    "frame": ["type": "string"],
                    "max_nodes": ["type": "integer"],
                    "max_chars": ["type": "integer"],
                    "out": ["type": "string"],
                    "tab_id": ["type": "string"],
                    "takeover": ["type": "boolean"],
                    "session_id": ["type": "string"]
                ]
            ]
        ],
        [
            "name": "browser_act",
            "description": "Execute steps atomically (with ref, selector, or semantic find) and return minimal incremental diff.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "steps": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "op": ["type": "string", "enum": ["click", "dblclick", "contextmenu", "click_xy", "hover", "fill", "type", "press", "select", "check", "drag", "scroll", "wait", "upload", "dialog", "frame"]],
                                "ref": ["type": "string"],
                                "selector": ["type": "string"],
                                "files": ["type": "array", "items": ["type": "string"]],
                                "find": [
                                    "type": "object",
                                    "properties": [
                                        "role": ["type": "string"],
                                        "name": ["type": "string"],
                                        "text": ["type": "string"],
                                        "label": ["type": "string"],
                                        "placeholder": ["type": "string"],
                                        "testid": ["type": "string"],
                                        "nth": ["type": "integer"]
                                    ]
                                ],
                                "to_ref": ["type": "string"],
                                "to_selector": ["type": "string"],
                                "x": ["type": "number"],
                                "y": ["type": "number"],
                                "text": ["type": "string"],
                                "delay_ms": ["type": "integer"],
                                "value": ["type": "string"],
                                "key": ["type": "string"],
                                "checked": ["type": "boolean"],
                                "direction": ["type": "string", "enum": ["up", "down", "left", "right"]],
                                "dx": ["type": "integer"],
                                "dy": ["type": "integer"],
                                "until": ["type": "string"],
                                "url": ["type": "string"],
                                "accept": ["type": "boolean"],
                                "prompt_text": ["type": "string"],
                                "frame": ["type": "string"],
                                "timeout_ms": ["type": "integer"]
                            ],
                            "required": ["op"]
                        ]
                    ],
                    "return": ["type": "string", "enum": ["diff", "snapshot", "none"]],
                    "detail": ["type": "string", "enum": ["compact", "interactive", "full"]],
                    "frame": ["type": "string"],
                    "tab_id": ["type": "string"],
                    "takeover": ["type": "boolean"],
                    "session_id": ["type": "string"]
                ],
                "required": ["steps"]
            ]
        ],
        [
            "name": "browser_inspect",
            "description": "Inspect page: read (Markdown), get (un-truncated element details), screenshot (annotate/scope/full_page), find, frames, logs, downloads, or dialog.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "mode": ["type": "string", "enum": ["read", "get", "screenshot", "find", "frames", "logs", "downloads", "dialog"]],
                    "ref": ["type": "string"],
                    "selector": ["type": "string"],
                    "annotate": ["type": "boolean"],
                    "full_page": ["type": "boolean"],
                    "max_width": ["type": "integer"],
                    "out": ["type": "string"],
                    "links": ["type": "boolean"],
                    "offset": ["type": "integer"],
                    "max_chars": ["type": "integer"],
                    "scope": ["type": "string"],
                    "role": ["type": "string"],
                    "name": ["type": "string"],
                    "text": ["type": "string"],
                    "label": ["type": "string"],
                    "placeholder": ["type": "string"],
                    "testid": ["type": "string"],
                    "limit": ["type": "integer"],
                    "enable": ["type": "boolean"],
                    "clear": ["type": "boolean"],
                    "level": ["type": "string", "enum": ["all", "error", "warn", "info"]],
                    "kind": ["type": "string", "enum": ["all", "console", "network", "error"]],
                    "filter": ["type": "string"],
                    "action": ["type": "string", "enum": ["accept", "dismiss", "arm", "status"]],
                    "accept": ["type": "boolean"],
                    "prompt_text": ["type": "string"],
                    "frame": ["type": "string"],
                    "tab_id": ["type": "string"],
                    "takeover": ["type": "boolean"],
                    "session_id": ["type": "string"]
                ],
                "required": ["mode"]
            ]
        ],
        [
            "name": "browser_eval",
            "description": "Evaluate JS expression or async statement block in page context.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "expression": ["type": "string"],
                    "frame": ["type": "string"],
                    "max_chars": ["type": "integer"],
                    "tab_id": ["type": "string"],
                    "takeover": ["type": "boolean"],
                    "session_id": ["type": "string"]
                ],
                "required": ["expression"]
            ]
        ]
    ]
}
