import Foundation
import CoreFoundation

enum MozhiMCPTool: String, CaseIterable {
    case list = "mozhi_list_documents"
    case open = "mozhi_open_document"
    case create = "mozhi_create_document"
    case read = "mozhi_read_map"
    case preview = "mozhi_preview_map"
    case edit = "mozhi_edit_map"
    case focus = "mozhi_focus_topic"
    case save = "mozhi_save_document"
    case close = "mozhi_close_document"

    static let previewSizeRange = 320...1440

    private static func text(_ description: String) -> MapObject {
        ["type": "string", "description": description]
    }

    private static func integer(_ description: String, _ low: Int, _ high: Int) -> MapObject {
        ["type": "integer", "description": description, "minimum": low, "maximum": high]
    }

    private static func object(_ properties: MapObject, required: [String]) -> MapObject {
        ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }

    private static let targetDocument: MapObject = ["documentId": text("文档 ID。后台和前台有多份文档时，请使用打开或新建时返回的 ID。")]
    private static let targetMap = targetDocument.merging(["sheetId": text("画布 ID。省略时使用文档的当前画布。")]) { _, newer in newer }
    private static let show: MapObject = ["type": "boolean", "default": false, "description": "仅在用户要看墨枝窗口时设为 true。默认在后台处理。"]

    var canStartApp: Bool { self == .create || self == .open }

    var properties: MapObject {
        switch self {
        case .list: return [:]
        case .open: return ["path": Self.text("现有 .xmind 文件的绝对路径。"), "show": Self.show]
        case .create: return ["title": Self.text("中心主题文字。"), "sheetTitle": Self.text("初始画布名称，默认画布 1。"), "show": Self.show]
        case .read:
            return Self.targetMap.merging([
                "topicId": Self.text("子树起点的主题 ID，默认中心主题。"),
                "query": Self.text("筛选标题、标签、备注中的这个词。"),
                "depth": Self.integer("返回起点下几层，默认 3。按关键词查找时默认查整棵子树。", 0, 191),
                "limit": Self.integer("每页的主题数，默认 100。", 1, 300),
                "offset": Self.integer("从第几条匹配结果起返回，默认 0。", 0, 120_000)
            ]) { _, newer in newer }
        case .preview:
            return Self.targetMap.merging([
                "maxDimension": Self.integer("PNG 最长边的像素上限，默认 1200。", Self.previewSizeRange.lowerBound, Self.previewSizeRange.upperBound),
                "theme": ["type": "string", "enum": ["current", "light", "dark"], "default": "current"]
            ]) { _, newer in newer }
        case .edit:
            return Self.targetMap.merging([
                "expectedRevision": Self.integer("可选。传入最近一次读取的 revision，避免覆盖期间发生的手工编辑。", 0, Int.max),
                "operations": Self.operationList
            ]) { _, newer in newer }
        case .focus:
            return Self.targetMap.merging(["topicId": Self.text("要在画布中选中并定位的主题 ID。"), "show": Self.show]) { _, newer in newer }
        case .save:
            return Self.targetDocument.merging(["path": Self.text("未命名文档需要提供 .xmind 绝对路径。保存现有文档时省略。提供新路径可另存为。")]) { _, newer in newer }
        case .close: return Self.targetDocument
        }
    }

    private var description: String {
        switch self {
        case .list: return "列出墨枝的文档、窗口可见性、画布、选中主题和版本。返回当前内存状态。"
        case .open: return "后台打开本地 .xmind 文件，返回文档和画布 ID。用户明确需要打开窗口时可传 show: true。"
        case .create: return "在后台新建导图，返回文档和中心主题 ID。用 mozhi_save_document 落盘。"
        case .read: return "读取导图主题树或关键词搜索结果。每条包含 ID、父主题、深度和内容。用 nextOffset 翻页，或指定 topicId 读取子树。"
        case .preview: return "从当前内存版本直接渲染完整画布，返回 PNG 图像及尺寸、版本。可查看后台文档和未保存的改动。"
        case .edit: return "以一个可撤销的事务编辑 .xmind。操作按顺序执行，使用 ref（例如 plan）为新增主题命名，在同一批次用 $plan 引用。失败时整批不提交。"
        case .focus: return "定位并选中主题，可进入收起分支。后台文档的定位可从预览读取，传 show: true 可显式显示窗口。"
        case .save: return "保存墨枝里的当前版本。未命名文档提供 .xmind 路径。已有同名文件时用于另存为的路径不会被覆盖。"
        case .close: return "关闭已保存且未打开窗口的后台文档，释放内存。"
        }
    }

    var definition: MapObject {
        let required: [String]
        switch self {
        case .open: required = ["path"]
        case .create: required = ["title"]
        case .edit: required = ["operations"]
        case .focus: required = ["topicId"]
        default: required = []
        }
        return ["name": rawValue, "description": description,
                "inputSchema": Self.object(properties, required: required),
                "annotations": ["readOnlyHint": self == .list || self == .read || self == .preview,
                                "destructiveHint": self == .edit || self == .save,
                                "idempotentHint": self == .list || self == .open || self == .read || self == .preview || self == .focus,
                                "openWorldHint": false]]
    }

    private static var operationList: MapObject {
        let id = text("既有主题 ID，或同一批次之前返回的 $ref。")
        let title = text("文字内容。")
        let ref = text("批次内唯一的引用名，例如 phase1，后续可以写 $phase1。")
        func operation(_ name: String, _ description: String, _ properties: MapObject, _ required: [String]) -> MapObject {
            let fields = properties.merging(["op": ["type": "string", "enum": [name]]]) { _, newer in newer }
            return object(fields, required: ["op"] + required).merging(["description": description]) { _, newer in newer }
        }
        let ids: MapObject = ["type": "array", "items": id, "minItems": 1, "maxItems": 200]
        let alternatives = [
            operation("add_topic", "新增指定父主题的子主题。省略 parentId 时添加到中心主题下。", ["parentId": id, "title": title, "ref": ref], ["title"]),
            operation("update_topic", "更新名称、纯文本备注、标签、链接或折叠状态。空字符串或空列表可以清除字段。", [
                "topicId": id, "title": title, "notes": Self.text("纯文本备注。"),
                "link": Self.text("网页、本地 file URL 或 xmind:#主题ID。空字符串移除链接。"),
                "labels": ["type": "array", "items": ["type": "string"], "maxItems": 30],
                "folded": ["type": "boolean"]
            ], ["topicId"]),
            operation("move_topic", "移动到目标下、目标之前或之后，保留原主题和子树。", [
                "topicId": id, "targetId": id, "placement": ["type": "string", "enum": ["inside", "before", "after"]]
            ], ["topicId", "targetId"]),
            operation("delete_topic", "删除一个分支及其子树。", ["topicId": id], ["topicId"]),
            operation("set_layout", "更改当前画布结构。", [
                "layout": ["type": "string", "enum": ["balanced", "right", "left", "down", "timeline"]]
            ], ["layout"]),
            operation("add_sheet", "新增一张画布；后续操作默认使用新画布。ref 引用新画布的中心主题。", [
                "title": title, "rootTitle": title, "ref": ref
            ], ["title"]),
            operation("rename_sheet", "重命名当前操作的画布。", ["title": title], ["title"]),
            operation("add_relationship", "在两个主题之间添加带名称的关联线。", ["fromId": id, "toId": id, "title": title], ["fromId", "toId"]),
            operation("add_boundary", "给同级连续主题添加外框。", ["topicIds": ids, "title": title], ["topicIds"]),
            operation("add_summary", "给同级连续主题添加概要。ref 引用概要主题。", ["topicIds": ids, "title": title, "ref": ref], ["topicIds"])
        ]
        return ["type": "array", "minItems": 1, "maxItems": 200, "items": ["oneOf": alternatives]]
    }
}

enum NativeMCP {
    private static let modernVersion = "2026-07-28"
    private static let handshakeVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let capabilities: MapObject = ["tools": [:] as MapObject]
    private static let instructions = "用 open_document 或 create_document 在后台加载导图，并在后续调用中传入返回的 documentId。用 read_map 获取结构和主题 ID，用 preview_map 查看原生画布 PNG。把连续修改放入一批 edit_map，调用 save_document 保存。仅在用户要看墨枝窗口时传入 show: true。"
    static let serverInfo: MapObject = ["name": "mozhi", "title": "墨枝",
                                      "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.5.0"]
    private static let protocolKey = "io.modelcontextprotocol/protocolVersion"

    static func run() {
        let input = MCPLineReader(STDIN_FILENO)
        var negotiated: String?
        do {
            while let line = try input.next() {
                guard !line.isEmpty else { continue }
                let response: MapObject?
                if let object = try? JSONSerialization.jsonObject(with: line) {
                    if let request = object as? MapObject { response = handle(request, negotiated: &negotiated) }
                    else { response = error(nil, -32600, "Invalid request") }
                } else {
                    response = error(nil, -32700, "Parse error")
                }
                if let response { try MCPLineReader.send(response, to: STDOUT_FILENO) }
            }
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        }
    }

    private static func handle(_ request: MapObject, negotiated: inout String?) -> MapObject? {
        guard request["jsonrpc"] as? String == "2.0", let method = request["method"] as? String else {
            return error(nil, -32600, "Invalid request")
        }
        guard let id = request["id"] else { return nil }
        guard validID(id) else { return error(nil, -32600, "Invalid request ID") }
        guard request["params"] == nil || request["params"] is MapObject else { return error(id, -32602, "Invalid parameters") }
        let params = request["params"] as? MapObject ?? [:]
        let meta = params["_meta"] as? MapObject
        let declared = meta?[protocolKey] as? String
        let modern = method == "server/discover" || declared != nil && declared != negotiated
        if modern && method != "server/discover" && declared != modernVersion {
            return error(id, -32022, "Unsupported protocol version",
                         data: ["supported": [modernVersion] + handshakeVersions, "requested": declared ?? ""])
        }

        func respond(_ result: MapObject) -> MapObject {
            var payload = result
            if modern {
                payload["resultType"] = "complete"
                payload["_meta"] = ["io.modelcontextprotocol/serverInfo": serverInfo]
                if method == "server/discover" || method == "tools/list" {
                    payload["ttlMs"] = 3_600_000
                    payload["cacheScope"] = "public"
                }
            }
            return ["jsonrpc": "2.0", "id": id, "result": payload]
        }

        switch method {
        case "server/discover":
            return respond(["supportedVersions": [modernVersion] + handshakeVersions, "capabilities": capabilities, "instructions": instructions])
        case "initialize":
            guard let version = params["protocolVersion"] as? String else { return error(id, -32602, "Missing protocolVersion") }
            let agreed = handshakeVersions.contains(version) ? version : handshakeVersions[0]
            negotiated = agreed
            return respond(["protocolVersion": agreed, "capabilities": capabilities, "serverInfo": serverInfo, "instructions": instructions])
        case "ping":
            return respond([:])
        case "tools/list":
            guard modern || negotiated != nil else { return error(id, -32600, "Initialize the MCP connection first") }
            return respond(["tools": MozhiMCPTool.allCases.map(\.definition)])
        case "tools/call":
            guard modern || negotiated != nil else { return error(id, -32600, "Initialize the MCP connection first") }
            guard let name = params["name"] as? String, let tool = MozhiMCPTool(rawValue: name),
                  params["arguments"] == nil || params["arguments"] is MapObject else {
                return error(id, -32602, "Unknown tool or invalid arguments")
            }
            let arguments = params["arguments"] as? MapObject ?? [:]
            let unexpected = Set(arguments.keys).subtracting(tool.properties.keys)
            guard unexpected.isEmpty else {
                return respond(toolError("不认识的参数：\(unexpected.sorted().joined(separator: "、"))。"))
            }
            do {
                let reply = try MCPListener.request(tool: tool, arguments: arguments)
                if let message = reply["error"] as? String { return respond(toolError(message)) }
                guard let result = reply["result"] as? MapObject else { throw MCPFailure("墨枝没有返回工具结果。") }
                let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes])
                var blocks: [MapObject] = [["type": "text", "text": String(decoding: data, as: UTF8.self)]]
                if let image = reply["image"] as? MapObject { blocks.append(image) }
                var content: MapObject = ["content": blocks]
                if modern || (negotiated ?? "") >= "2025-06-18" { content["structuredContent"] = result }
                return respond(content)
            } catch {
                return respond(toolError(error.localizedDescription))
            }
        default:
            return error(id, -32601, "Method not found")
        }
    }

    private static func validID(_ id: Any) -> Bool {
        if id is String { return true }
        guard let value = id as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return false }
        return value.doubleValue.isFinite && value.doubleValue.rounded(.towardZero) == value.doubleValue
    }

    private static func toolError(_ text: String) -> MapObject {
        ["isError": true, "content": [["type": "text", "text": text]]]
    }

    private static func error(_ id: Any?, _ code: Int, _ message: String, data: MapObject? = nil) -> MapObject {
        var detail: MapObject = ["code": code, "message": message]
        if let data { detail["data"] = data }
        return ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": detail]
    }
}
