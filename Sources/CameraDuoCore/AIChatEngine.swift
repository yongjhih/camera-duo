import Foundation

/// Chat backend mode for Camera Duo's built-in AI assistant.
public enum AIChatBackendMode: String, Codable, CaseIterable, Sendable, Identifiable {
    /// 100% offline deterministic natural-language intent engine backed directly by `CameraDuoMCPRouter`.
    case onDeviceMCP = "on-device-mcp"
    /// Remote OpenAI-compatible or local `ai-proxy` endpoint (`/v1/chat/completions`) with MCP tool calling.
    case openAICompatible = "openai-compatible"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .onDeviceMCP: return "On-Device MCP (Offline)"
        case .openAICompatible: return "OpenAI / ai-proxy Endpoint"
        }
    }
}

/// Configuration for optional external LLM / `ai-proxy` backend.
public struct AIChatBackendConfig: Equatable, Codable, Sendable {
    public var mode: AIChatBackendMode
    public var endpointURL: String
    public var model: String
    public var apiKey: String

    public init(
        mode: AIChatBackendMode = .onDeviceMCP,
        endpointURL: String = "http://127.0.0.1:8788/v1/chat/completions",
        model: String = "gemini-2.5-flash",
        apiKey: String = ""
    ) {
        self.mode = mode
        self.endpointURL = endpointURL
        self.model = model
        self.apiKey = apiKey
    }
}

/// Record of an MCP tool invoked by the AI Chat assistant.
public struct AIChatToolInvocation: Equatable, Codable, Sendable, Identifiable {
    public let id: UUID
    public let toolName: String
    public let argumentsJSON: String
    public let resultPreview: String
    public let succeeded: Bool

    public init(
        id: UUID = UUID(),
        toolName: String,
        argumentsJSON: String,
        resultPreview: String,
        succeeded: Bool
    ) {
        self.id = id
        self.toolName = toolName
        self.argumentsJSON = argumentsJSON
        self.resultPreview = resultPreview
        self.succeeded = succeeded
    }
}

/// A single message in Camera Duo's in-app AI Chat timeline.
public struct AIChatMessage: Equatable, Codable, Sendable, Identifiable {
    public enum Role: String, Codable, Sendable {
        case user
        case assistant
    }

    public let id: UUID
    public let role: Role
    public let text: String
    public let timestamp: TimeInterval
    public let toolInvocations: [AIChatToolInvocation]

    public init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        timestamp: TimeInterval = 0,
        toolInvocations: [AIChatToolInvocation] = []
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
        self.toolInvocations = toolInvocations
    }
}

/// Planned MCP tool invocation parsed from a natural-language prompt (zh-TW + English).
public struct AIChatPlannedCall: Equatable, Sendable {
    public let toolName: String
    public let arguments: [String: MCPJSONValue]

    public init(toolName: String, arguments: [String: MCPJSONValue] = [:]) {
        self.toolName = toolName
        self.arguments = arguments
    }
}

/// Cross-platform in-app AI Chat engine that translates natural-language requests into real
/// `CameraDuoMCPRouter` tool calls (working both offline and with remote LLM tool-calling loops).
public final class CameraDuoAIChatEngine: Sendable {
    private let router: CameraDuoMCPRouter

    public init(router: CameraDuoMCPRouter) {
        self.router = router
    }

    /// Suggested quick prompts surfaced in SwiftUI AI Chat.
    public static let quickPrompts: [String] = [
        "切到 4K 30fps HDR 並開啟過曝斑馬紋",
        "開啟 Flow 3 Pro 雲台追蹤並設為置中構圖",
        "把雲台回中，EV 調整為 -0.3",
        "檢查目前相機狀態、雲台與空間影片列表",
        "開始錄影"
    ]

    /// Parses bilingual (zh-TW / English) camera, calibration, DockKit gimbal, and export intents.
    public static func planOnDeviceCalls(for prompt: String) -> [AIChatPlannedCall] {
        let lower = prompt.lowercased()
        var calls: [AIChatPlannedCall] = []

        // 1. Capture profile switching
        if lower.contains("4k") && (lower.contains("sdr") || lower.contains("關 hdr") || lower.contains("關閉 hdr")) {
            calls.append(AIChatPlannedCall(toolName: "select_capture_profile", arguments: ["profileId": .string("route-b-4k30-sdr")]))
        } else if lower.contains("4k") {
            calls.append(AIChatPlannedCall(toolName: "select_capture_profile", arguments: ["profileId": .string("route-b-4k30-hdr")]))
        } else if lower.contains("60fps") || lower.contains("60 fps") || lower.contains("1080p60") || lower.contains("1080p 60") {
            calls.append(AIChatPlannedCall(toolName: "select_capture_profile", arguments: ["profileId": .string("route-b-1080p60-hdr")]))
        } else if lower.contains("route a") || lower.contains("原生") || lower.contains("native") {
            calls.append(AIChatPlannedCall(toolName: "select_capture_profile", arguments: ["profileId": .string("route-a-1080p30-native")]))
        }

        // 2. Viewfinder controls (EV, Zebra, Peaking, AE/AF Lock, Torch, Photo/Video)
        var vfArgs: [String: MCPJSONValue] = [:]
        if let ev = extractEV(from: lower) {
            vfArgs["exposureBiasEV"] = .number(ev)
        }
        if lower.contains("斑馬") || lower.contains("zebra") || lower.contains("ゼブラ") || lower.contains("지브라") {
            vfArgs["showZebraOverexposure"] = .bool(!(lower.contains("關斑馬") || lower.contains("關閉斑馬") || lower.contains("disable zebra") || lower.contains("zebra off")))
        }
        if lower.contains("峰值") || lower.contains("peaking") || lower.contains("ピーキング") || lower.contains("피킹") {
            vfArgs["showFocusPeaking"] = .bool(!(lower.contains("關峰值") || lower.contains("關閉峰值") || lower.contains("disable peaking")))
        }
        if lower.contains("固定對焦") || lower.contains("鎖定焦距") || lower.contains("手動對焦") || lower.contains("manual focus") || lower.contains("focus lock") || lower.contains("ピント固定") || lower.contains("초점 고정") {
            let unlock = lower.contains("解鎖") || lower.contains("解除") || lower.contains("unlock") || lower.contains("自動對焦")
            vfArgs["lockFocus"] = .bool(!unlock)
        }
        if lower.contains("鎖定對焦") || lower.contains("鎖定曝光") || lower.contains("ae/af") || lower.contains("lock focus") {
            vfArgs["lockAEAF"] = .bool(!(lower.contains("解鎖") || lower.contains("解除") || lower.contains("unlock")))
        }
        if lower.contains("高溫") || lower.contains("過熱") || lower.contains("剩餘") || lower.contains("拍多久") || lower.contains("thermal") || lower.contains("remaining") || lower.contains("overheat") || lower.contains("高温") || lower.contains("残り") || lower.contains("발열") || lower.contains("남은") {
            calls.append(AIChatPlannedCall(toolName: "get_camera_state"))
        }
        if lower.contains("水平線") || lower.contains("level") {
            vfArgs["showHorizonLevel"] = .bool(!(lower.contains("關水平") || lower.contains("關閉水平") || lower.contains("hide level")))
        }
        if lower.contains("補光") || lower.contains("手電筒") || lower.contains("torch") {
            let off = lower.contains("關補光") || lower.contains("關閉補光") || lower.contains("torch off")
            vfArgs["torchMode"] = .string(off ? "off" : "on")
        }
        if lower.contains("空間照片") || lower.contains("spatial photo") {
            vfArgs["mediaKind"] = .string("spatial-photo")
        } else if lower.contains("空間影片") || lower.contains("spatial video") {
            vfArgs["mediaKind"] = .string("spatial-video")
        }
        if lower.contains("usb") || lower.contains("外接") {
            vfArgs["saveDestination"] = .string("external-usb")
        }
        if !vfArgs.isEmpty {
            calls.append(AIChatPlannedCall(toolName: "set_viewfinder_controls", arguments: vfArgs))
        }

        // 3. DockKit / Insta360 Flow 3 Pro Gimbal controls
        let mentionsGimbal = lower.contains("雲台") || lower.contains("dockkit") || lower.contains("flow") || lower.contains("gimbal") || lower.contains("追蹤") || lower.contains("track")
        if mentionsGimbal {
            if lower.contains("回中") || lower.contains("置中重設") || lower.contains("recenter") || lower.contains("reset gimbal") {
                calls.append(AIChatPlannedCall(toolName: "control_dockkit_gimbal", arguments: ["action": .string("recenter")]))
            }
            if lower.contains("點頭") || lower.contains("nod") || lower.contains("yes") {
                calls.append(AIChatPlannedCall(toolName: "control_dockkit_gimbal", arguments: ["action": .string("animate"), "animation": .string("yes")]))
            }
            if lower.contains("喚醒") || lower.contains("wakeup") {
                calls.append(AIChatPlannedCall(toolName: "control_dockkit_gimbal", arguments: ["action": .string("animate"), "animation": .string("wakeup")]))
            }

            var trackArgs: [String: MCPJSONValue] = [:]
            if lower.contains("停止追蹤") || lower.contains("關閉追蹤") || lower.contains("鎖定雲台") || lower.contains("lock gimbal") || lower.contains("manual") {
                trackArgs["trackingMode"] = .string(DockKitTrackingMode.manualLocked.rawValue)
            } else if lower.contains("立體追蹤") || lower.contains("stereo track") {
                trackArgs["trackingMode"] = .string(DockKitTrackingMode.customStereoTracking.rawValue)
            } else if lower.contains("追蹤") || lower.contains("track") {
                trackArgs["trackingMode"] = .string(DockKitTrackingMode.systemTracking.rawValue)
            }

            if lower.contains("左") || lower.contains("left") {
                trackArgs["framingPosition"] = .string(DockKitFramingPosition.left.rawValue)
            } else if lower.contains("右") || lower.contains("right") {
                trackArgs["framingPosition"] = .string(DockKitFramingPosition.right.rawValue)
            } else if lower.contains("置中") || lower.contains("center") {
                trackArgs["framingPosition"] = .string(DockKitFramingPosition.center.rawValue)
            }

            if !trackArgs.isEmpty {
                calls.append(AIChatPlannedCall(toolName: "set_dockkit_tracking", arguments: trackArgs))
            } else if calls.isEmpty {
                calls.append(AIChatPlannedCall(toolName: "get_dockkit_status"))
            }
        }

        // 4. Recording start / stop
        if lower.contains("停止錄") || lower.contains("結束錄") || lower.contains("stop record") {
            calls.append(AIChatPlannedCall(toolName: "stop_recording"))
        } else if lower.contains("開始錄") || lower.contains("啟動錄") || lower.contains("start record") {
            calls.append(AIChatPlannedCall(toolName: "start_recording"))
        }

        // 5. Status / Clips / Calibration inspection
        if lower.contains("狀態") || lower.contains("status") || lower.contains("容量") || lower.contains("state") {
            calls.append(AIChatPlannedCall(toolName: "get_camera_state"))
            calls.append(AIChatPlannedCall(toolName: "get_dockkit_status"))
        }
        if lower.contains("列表") || lower.contains("影片") && (lower.contains("有哪些") || lower.contains("list") || lower.contains("clips")) {
            calls.append(AIChatPlannedCall(toolName: "list_recorded_clips"))
        }
        if lower.contains("校準") || lower.contains("calibration") || lower.contains("metadata") {
            calls.append(AIChatPlannedCall(toolName: "get_calibration"))
        }

        // Default fallback: inspect live state + DockKit status so the assistant always answers grounded in live telemetry
        if calls.isEmpty {
            calls.append(AIChatPlannedCall(toolName: "get_camera_state"))
            calls.append(AIChatPlannedCall(toolName: "get_dockkit_status"))
        }

        return calls
    }

    /// Executes an on-device chat turn by planning & dispatching MCP tool calls through `CameraDuoMCPRouter`.
    public func respondOnDevice(to prompt: String, timestamp: TimeInterval = 0) async -> AIChatMessage {
        let planned = Self.planOnDeviceCalls(for: prompt)
        var invocations: [AIChatToolInvocation] = []
        var summaryLines: [String] = []

        for call in planned {
            let invocation = await executeMCPTool(call)
            invocations.append(invocation)
            if invocation.succeeded {
                summaryLines.append("• `\(call.toolName)` 已執行完成")
            } else {
                summaryLines.append("• `\(call.toolName)` 無法執行：\(invocation.resultPreview)")
            }
        }

        let header = invocations.allSatisfy(\.succeeded)
            ? "已透過內建 MCP Service 完成 \(invocations.count) 項操作："
            : "已執行 \(invocations.count) 項 MCP 指令（部分受硬體或狀態護欄限制）："

        let reply = ([header] + summaryLines).joined(separator: "\n")
        return AIChatMessage(
            role: .assistant,
            text: reply,
            timestamp: timestamp,
            toolInvocations: invocations
        )
    }

    /// Executes a single MCP tool via `CameraDuoMCPRouter` JSON-RPC 2.0.
    public func executeMCPTool(_ call: AIChatPlannedCall) async -> AIChatToolInvocation {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let argsData = (try? encoder.encode(MCPJSONValue.object(call.arguments))) ?? Data("{}".utf8)
        let argsJSON = String(data: argsData, encoding: .utf8) ?? "{}"

        let rpcPayload: MCPJSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": .number(1),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string(call.toolName),
                "arguments": .object(call.arguments)
            ])
        ])
        let body = (try? encoder.encode(rpcPayload)) ?? Data()
        let response = await router.handleJSONRPC(body: body)

        guard let parsed = try? JSONDecoder().decode(MCPJSONValue.self, from: response.body).objectValue,
              let result = parsed["result"]?.objectValue else {
            return AIChatToolInvocation(
                toolName: call.toolName,
                argumentsJSON: argsJSON,
                resultPreview: "MCP JSON-RPC error (HTTP \(response.statusCode))",
                succeeded: false
            )
        }

        let isError = result["isError"]?.boolValue ?? false
        let text: String
        if case .array(let content)? = result["content"],
           let first = content.first?.objectValue?["text"]?.stringValue {
            text = first
        } else {
            text = "{}"
        }

        let preview = text.count > 220 ? String(text.prefix(220)) + "…" : text
        return AIChatToolInvocation(
            toolName: call.toolName,
            argumentsJSON: argsJSON,
            resultPreview: preview,
            succeeded: !isError
        )
    }

    /// Builds an OpenAI-compatible `/v1/chat/completions` JSON request body exposing all Camera Duo MCP tools.
    public static func makeOpenAICompatiblePayload(
        model: String,
        history: [AIChatMessage],
        userPrompt: String
    ) -> Data {
        var messages: [MCPJSONValue] = [
            .object([
                "role": .string("system"),
                "content": .string("You are Camera Duo's built-in iOS spatial video & Apple DockKit (Insta360 Flow 3 Pro) assistant. Use the provided MCP tools to inspect and control the live camera, optical calibration, and gimbal. Be concise and reply in the user's language.")
            ])
        ]
        for msg in history.suffix(8) {
            messages.append(.object([
                "role": .string(msg.role.rawValue),
                "content": .string(msg.text)
            ]))
        }
        messages.append(.object([
            "role": .string("user"),
            "content": .string(userPrompt)
        ]))

        let openAITools: [MCPJSONValue] = CameraDuoMCPRouter.toolDefinitions.compactMap { def in
            guard let obj = def.objectValue,
                  let name = obj["name"],
                  let desc = obj["description"],
                  let schema = obj["inputSchema"] else { return nil }
            return .object([
                "type": .string("function"),
                "function": .object([
                    "name": name,
                    "description": desc,
                    "parameters": schema
                ])
            ])
        }

        let payload: MCPJSONValue = .object([
            "model": .string(model),
            "messages": .array(messages),
            "tools": .array(openAITools)
        ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(payload)) ?? Data("{}".utf8)
    }

    private static func extractEV(from text: String) -> Double? {
        guard text.contains("ev") || text.contains("曝光") else { return nil }
        // Match number immediately following "ev" / "曝光" (e.g. "EV -0.4", "曝光調整為 +0.7")
        let afterKeyword = #"(?:ev|曝光)[^0-9+\-.]{0,8}([+-]?\d+(?:\.\d+)?)"#
        if let regex = try? NSRegularExpression(pattern: afterKeyword, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let numRange = Range(match.range(at: 1), in: text),
           let value = Double(text[numRange]) {
            return value
        }
        // Fallback: number immediately preceding "ev" (e.g. "-0.3 EV")
        let beforeKeyword = #"([+-]?\d+(?:\.\d+)?)\s*ev\b"#
        if let regex = try? NSRegularExpression(pattern: beforeKeyword, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let numRange = Range(match.range(at: 1), in: text),
           let value = Double(text[numRange]) {
            return value
        }
        return nil
    }
}
