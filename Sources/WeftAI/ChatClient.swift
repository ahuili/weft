import Foundation

/// JSONSerialization 会把布尔值和浮点数也桥接为 NSNumber，不能先转 Int 再检查。
package enum AIJSON {
    static func uint32(_ value: Any?) -> UInt32? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(n) else { return nil }
        return UInt32(exactly: n)
    }

    package static func windowID(_ value: Any?, valid: Set<UInt32>) -> UInt32? {
        guard let id = uint32(value), valid.contains(id) else { return nil }
        return id
    }
}

/// 每个面板操作独立持有一份。即使底层不响应取消，旧任务也不能改新一轮的内容或忙碌状态。
@MainActor
package final class AIRequest {
    private var generation = 0
    private var task: Task<Void, Never>?

    package init() {}

    package func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
    }

    package func run<Value>(_ operation: @escaping @MainActor () async throws -> Value,
                            receive: @escaping @MainActor (Result<Value, Error>) -> Void) {
        cancel()
        let current = generation
        task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let result: Result<Value, Error>
            do { result = .success(try await operation()) }
            catch { result = .failure(error) }
            guard let self, self.generation == current, !Task.isCancelled else { return }
            self.task = nil
            receive(result)
        }
    }
}

/// 极简 OpenAI Chat Completions 客户端（支持 tools）。消息用字典表示，方便原样回传 tool_calls。
public final class ChatClient {
    public let config: AIConfig
    public init(config: AIConfig) { self.config = config }

    public struct ToolCall {
        public var id: String
        public var name: String
        public var arguments: String
    }

    public struct Reply {
        public var content: String?
        public var toolCalls: [ToolCall]
        /// 原始 assistant 消息，追加回对话历史
        public var rawMessage: [String: Any]
    }

    public func complete(messages: [[String: Any]], tools: [[String: Any]], toolChoice: Any = "auto", timeout: TimeInterval = 90) async throws -> Reply {
        guard config.isConfigured else { throw AIError.notConfigured }
        guard let base = config.normalizedBaseURL, let url = URL(string: base + "/chat/completions") else { throw AIError.badURL }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let k = config.apiKey, !k.isEmpty { req.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization") }
        var body: [String: Any] = ["model": config.model, "messages": messages, "temperature": 0.2]
        if !tools.isEmpty { body["tools"] = tools; body["tool_choice"] = toolChoice }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        try AIError.check(resp)
        return try Self.parseReply(data)
    }

    package static func parseReply(_ data: Data) throws -> Reply {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (obj["choices"] as? [[String: Any]])?.first,
              let msg = choice["message"] as? [String: Any] else { throw AIError.badResponse("缺少回复消息") }
        let rawCalls = msg["tool_calls"]
        guard rawCalls == nil || rawCalls is NSNull || rawCalls is [[String: Any]] else {
            throw AIError.badResponse("工具调用格式无效")
        }
        let calls = try (rawCalls as? [[String: Any]] ?? []).map { c -> ToolCall in
            guard let id = c["id"] as? String, !id.isEmpty, let f = c["function"] as? [String: Any],
                  let name = f["name"] as? String, !name.isEmpty,
                  let args = f["arguments"] as? String,
                  (try? JSONSerialization.jsonObject(with: Data(args.utf8))) is [String: Any] else {
                throw AIError.badResponse("工具名称或参数缺失、格式无效")
            }
            return ToolCall(id: id, name: name, arguments: args)
        }
        guard !calls.isEmpty || (msg["content"] as? String)?.isEmpty == false else { throw AIError.badResponse("回复为空") }
        // 回传给模型时只保留协议字段（去掉 reasoning_content 等扩展字段）
        var raw: [String: Any] = ["role": "assistant", "content": msg["content"] as? String ?? ""]
        if let tc = msg["tool_calls"] { raw["tool_calls"] = tc }
        return Reply(content: msg["content"] as? String, toolCalls: calls, rawMessage: raw)
    }
}
