import Darwin
import Foundation
import XCTest
@testable import AlwaysDiveCore

// MARK: - Test Doubles

private final class InMemorySecretStore: SecretStoreProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String]

    init(_ initial: [String: String] = [:]) {
        self.storage = initial
    }

    func secret(for account: String) -> String? {
        lock.withLock { storage[account] }
    }

    func setSecret(_ value: String, for account: String) throws {
        lock.withLock { storage[account] = value }
    }

    func deleteSecret(for account: String) throws {
        lock.withLock { _ = storage.removeValue(forKey: account) }
    }

    func hasSecret(for account: String) -> Bool {
        lock.withLock { !(storage[account]?.isEmpty ?? true) }
    }
}

private final class MockHTTPProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]

    static func register(id: String, handler: @escaping Handler) {
        lock.withLock { handlers[id] = handler }
    }

    static func unregister(id: String) {
        lock.withLock { _ = handlers.removeValue(forKey: id) }
    }

    static func makeSession(id: String) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockHTTPProtocol.self]
        config.httpAdditionalHeaders = ["X-AlwaysDive-Mock-ID": id]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let mockID = request.value(forHTTPHeaderField: "X-AlwaysDive-Mock-ID") ?? ""
        let handler = Self.lock.withLock { Self.handlers[mockID] }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        // Preserve request body when URLSession converts httpBody into httpBodyStream.
        var normalized = request
        if normalized.httpBody == nil, let stream = request.httpBodyStream {
            normalized.httpBody = Self.readAll(from: stream)
        }

        do {
            let (response, data) = try handler(normalized)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private static func readAll(from stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 {
                data.append(buffer, count: count)
            } else {
                break
            }
        }
        return data
    }
}

private func makeHTTPResponse(
    url: URL,
    statusCode: Int = 200,
    headers: [String: String] = ["Content-Type": "application/json"]
) -> HTTPURLResponse {
    guard let response = HTTPURLResponse(
        url: url,
        statusCode: statusCode,
        httpVersion: "HTTP/1.1",
        headerFields: headers
    ) else {
        preconditionFailure("Failed to construct HTTPURLResponse for \(url)")
    }
    return response
}

// MARK: - Provider Tests

final class ProviderTests: XCTestCase {

    // MARK: - Decision Providers

    func testOpenAIDecisionsSinglePredicateSchemaAndCustomPrompt() async throws {
        let mockID = UUID().uuidString
        defer { MockHTTPProtocol.unregister(id: mockID) }

        MockHTTPProtocol.register(id: mockID) { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/decisions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-openai-token")

            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["model"] as? String, "gpt-6-luna")
            let input = try XCTUnwrap(json["input"] as? String)
            XCTAssertFalse(input.contains("Operator guidance:"))
            let questions = try XCTUnwrap(json["questions"] as? [[String: Any]])
            XCTAssertEqual(questions.count, 1)
            XCTAssertEqual(questions[0]["type"] as? String, "predicate")
            XCTAssertEqual(questions[0]["name"] as? String, "is_computer_command")
            let instructions = try XCTUnwrap(questions[0]["instructions"] as? String)
            if input.contains("custom-check") {
                XCTAssertEqual(instructions, "只判断是不是打开软件的指令")
            } else {
                XCTAssertEqual(instructions, DecisionPromptBuilder.defaultDecisionPrompt)
            }

            let responseJSON = """
            {
              "model": "gpt-6-luna",
              "answers": [
                {
                  "type": "predicate",
                  "name": "is_computer_command",
                  "probability": 0.96
                }
              ],
              "usage": {"input_tokens": 180, "output_tokens": 0, "total_tokens": 180}
            }
            """
            return (makeHTTPResponse(url: try XCTUnwrap(request.url)), Data(responseJSON.utf8))
        }

        let secrets = InMemorySecretStore(["OPENAI_API_KEY": "test-openai-token"])
        let config = DecisionConfig(
            presetID: "openai-gpt-6-luna",
            mode: .cloud,
            protocolKind: .openAIDecisions,
            endpoint: "https://api.openai.com/v1/decisions",
            modelID: "gpt-6-luna",
            triggerThreshold: 0.75,
            keychainAccount: "OPENAI_API_KEY"
        )

        let provider = OpenAIDecisionProvider(
            config: config,
            secrets: secrets,
            session: MockHTTPProtocol.makeSession(id: mockID)
        )
        let result = try await provider.decide(
            DecisionContext(transcript: "  Hey Skydive, open Safari and check my calendar.  ")
        )

        XCTAssertEqual(result.route, .triggerSkydive)
        XCTAssertEqual(result.triggerProbability, 0.96, accuracy: 0.001)
        XCTAssertEqual(result.confidence, 0.96, accuracy: 0.001)
        XCTAssertEqual(result.cleanedCommand, "Hey Skydive, open Safari and check my calendar.")

        var customConfig = config
        customConfig.customSystemPrompt = "  只判断是不是打开软件的指令  "
        let customProvider = OpenAIDecisionProvider(
            config: customConfig,
            secrets: secrets,
            session: MockHTTPProtocol.makeSession(id: mockID)
        )
        let customResult = try await customProvider.decide(
            DecisionContext(transcript: "custom-check open Safari")
        )
        XCTAssertEqual(customResult.route, .triggerSkydive)
    }

    func testOpenAIDecisionsDowngradesMarginalScoreBelowThreshold() async throws {
        let mockID = UUID().uuidString
        defer { MockHTTPProtocol.unregister(id: mockID) }

        MockHTTPProtocol.register(id: mockID) { request in
            let responseJSON = """
            {
              "model": "gpt-6-luna",
              "answers": [
                {"type": "predicate", "name": "is_computer_command", "probability": 0.60}
              ]
            }
            """
            return (makeHTTPResponse(url: try XCTUnwrap(request.url)), Data(responseJSON.utf8))
        }

        let secrets = InMemorySecretStore(["OPENAI_API_KEY": "test-key"])
        let config = DecisionConfig(triggerThreshold: 0.80)
        let provider = OpenAIDecisionProvider(
            config: config,
            secrets: secrets,
            session: MockHTTPProtocol.makeSession(id: mockID)
        )
        let result = try await provider.decide(DecisionContext(transcript: "maybe open notes"))
        XCTAssertEqual(result.route, .ignore)
        XCTAssertEqual(result.triggerProbability, 0.60, accuracy: 0.001)
    }

    func testGeminiDecisionsNoulMapContract() async throws {
        let mockID = UUID().uuidString
        defer { MockHTTPProtocol.unregister(id: mockID) }

        MockHTTPProtocol.register(id: mockID) { request in
            XCTAssertEqual(request.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/decisions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "test-gemini-key")

            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["model"] as? String, "gemini-decision-1")
            let questions = try XCTUnwrap(json["questions"] as? [String: Any])
            XCTAssertEqual(questions.count, 1)
            let noulQ = try XCTUnwrap(questions["is_computer_command"] as? [String: Any])
            XCTAssertEqual(noulQ["type"] as? String, "noul")
            XCTAssertEqual(noulQ["instructions"] as? String, DecisionPromptBuilder.defaultDecisionPrompt)

            let responseJSON = """
            {
              "answers": {
                "is_computer_command": {"type": "noul", "noul": 0.08, "confidence": 0.92}
              },
              "usageMetadata": {"promptTokenCount": 90, "candidatesTokenCount": 0, "totalTokenCount": 90}
            }
            """
            return (makeHTTPResponse(url: try XCTUnwrap(request.url)), Data(responseJSON.utf8))
        }

        let secrets = InMemorySecretStore(["GEMINI_API_KEY": "test-gemini-key"])
        let config = DecisionConfig(
            presetID: "gemini-decision-1",
            mode: .cloud,
            protocolKind: .geminiDecisions,
            endpoint: "https://generativelanguage.googleapis.com/v1beta/decisions",
            modelID: "gemini-decision-1",
            keychainAccount: "GEMINI_API_KEY"
        )
        let provider = GeminiDecisionProvider(
            config: config,
            secrets: secrets,
            session: MockHTTPProtocol.makeSession(id: mockID)
        )
        let result = try await provider.decide(
            DecisionContext(transcript: "我昨天跟朋友聊起那个项目，等会儿吃晚饭再看吧")
        )
        XCTAssertEqual(result.route, .ignore)
        XCTAssertEqual(result.triggerProbability, 0.08, accuracy: 0.001)
    }

    func testSystemOneSupportsTypeSafeJevCloudflareClefAndOllama() async throws {
        let mockID = UUID().uuidString
        defer { MockHTTPProtocol.unregister(id: mockID) }

        MockHTTPProtocol.register(id: mockID) { request in
            let url = try XCTUnwrap(request.url)
            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let questions = try XCTUnwrap(json["questions"] as? [String: Any])
            XCTAssertEqual(questions.count, 1)
            let q = try XCTUnwrap(questions["is_computer_command"] as? [String: Any])
            XCTAssertEqual(q["type"] as? String, "noul")

            if url.absoluteString.contains("cloudflare.com") {
                let cfResponse = """
                {
                  "success": true,
                  "result": {
                    "answers": {
                      "is_computer_command": {"type": "noul", "noul": 0.94}
                    }
                  }
                }
                """
                return (makeHTTPResponse(url: url), Data(cfResponse.utf8))
            }

            let directResponse = """
            {
              "answers": {
                "is_computer_command": {"type": "noul", "noul": 0.90}
              }
            }
            """
            return (makeHTTPResponse(url: url), Data(directResponse.utf8))
        }

        let session = MockHTTPProtocol.makeSession(id: mockID)
        let secrets = InMemorySecretStore([
            "TYPESAFE_API_KEY": "ts-key",
            "CLOUDFLARE_AUTH_TOKEN": "cf-token",
        ])

        // 1. Ollama local System One requires no API key.
        let ollamaConfig = DecisionConfig(
            presetID: "ollama-clef-flash",
            mode: .local,
            protocolKind: .ollamaSystemOne,
            endpoint: "http://127.0.0.1:11434/v1/systemone",
            modelID: "clef-flash",
            keychainAccount: nil
        )
        let ollamaProvider = SystemOneDecisionProvider(config: ollamaConfig, secrets: secrets, session: session)
        let ollamaRes = try await ollamaProvider.decide(DecisionContext(transcript: "帮我把PDF保存到桌面"))
        XCTAssertEqual(ollamaRes.route, .triggerSkydive)
        XCTAssertEqual(ollamaRes.triggerProbability, 0.90, accuracy: 0.001)

        // 2. Cloudflare Clef expands {ACCOUNT_ID} and unwraps `result.answers`.
        let cfConfig = DecisionConfig(
            presetID: "cloudflare-clef-flash",
            mode: .cloud,
            protocolKind: .cloudflareClef,
            endpoint: "https://api.cloudflare.com/client/v4/accounts/{ACCOUNT_ID}/ai/run/@cf/cloudflare/clef-flash",
            modelID: "clef-flash",
            cloudflareAccountID: "acct-123",
            keychainAccount: "CLOUDFLARE_AUTH_TOKEN"
        )
        let cfProvider = SystemOneDecisionProvider(config: cfConfig, secrets: secrets, session: session)
        let cfRes = try await cfProvider.decide(DecisionContext(transcript: "Open Calendar"))
        XCTAssertEqual(cfRes.route, .triggerSkydive)
        XCTAssertEqual(cfRes.triggerProbability, 0.94, accuracy: 0.001)
    }

    func testLocalChatDecisionStripsThinkBlocksAndMarkdownFences() async throws {
        let mockID = UUID().uuidString
        defer { MockHTTPProtocol.unregister(id: mockID) }

        MockHTTPProtocol.register(id: mockID) { request in
            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["think"] as? Bool, false)
            XCTAssertNil(json["format"], "Must not combine think:false with Ollama format schema")
            let sentMessages = try XCTUnwrap(json["messages"] as? [[String: String]])
            XCTAssertEqual(sentMessages.count, 14, "Expected system + 6 bilingual few-shot pairs + live user state")
            let sysPrompt = sentMessages[0]["content", default: ""]
            XCTAssertTrue(sysPrompt.contains(DecisionPromptBuilder.defaultDecisionPrompt))
            XCTAssertFalse(sysPrompt.contains("wait_more"))

            let ollamaReply = """
            {
              "message": {
                "role": "assistant",
                "content": "<think>User clearly asks computer to save a PDF.</think>\\n```json\\n{\\"probability\\": 0.95}\\n```"
              },
              "done": true
            }
            """
            return (makeHTTPResponse(url: try XCTUnwrap(request.url)), Data(ollamaReply.utf8))
        }

        let config = DecisionConfig(
            presetID: "ollama-qwen3.5-0.8b",
            mode: .local,
            protocolKind: .localChatGate,
            endpoint: "http://127.0.0.1:11434/api/chat",
            modelID: "qwen3.5:0.8b",
            triggerThreshold: 0.75,
            keychainAccount: nil
        )
        let provider = LocalChatDecisionProvider(
            config: config,
            secrets: InMemorySecretStore(),
            session: MockHTTPProtocol.makeSession(id: mockID)
        )
        let result = try await provider.decide(
            DecisionContext(transcript: "嘿 Skydive，帮我把浏览器里刚才打开的PDF保存到桌面")
        )

        XCTAssertEqual(result.route, .triggerSkydive)
        XCTAssertEqual(result.triggerProbability, 0.95, accuracy: 0.001)
        XCTAssertEqual(result.cleanedCommand, "嘿 Skydive，帮我把浏览器里刚才打开的PDF保存到桌面")

        // Verify unclosed <think>, backward-compatible route/trigger JSON, bare numeric, and plain token fallbacks.
        let sanitized = LocalChatDecisionProvider.sanitizeModelOutput(
            "<think>reasoning cut off {\"probability\":0.05}"
        )
        XCTAssertEqual(sanitized, "{\"probability\":0.05}")

        let legacyIgnore = try LocalChatDecisionProvider.parseDecisionText(
            "{\"route\":\"ignore\",\"confidence\":0.96}",
            context: DecisionContext(transcript: "这个 Skydive 怎么老是触发"),
            config: config,
            latencyMs: 10,
            providerName: "test"
        )
        XCTAssertEqual(legacyIgnore.route, .ignore)
        XCTAssertEqual(legacyIgnore.triggerProbability, 0.04, accuracy: 0.001)

        let bareNumeric = try LocalChatDecisionProvider.parseDecisionText(
            "0.88",
            context: DecisionContext(transcript: "打开日历"),
            config: config,
            latencyMs: 8,
            providerName: "test"
        )
        XCTAssertEqual(bareNumeric.route, .triggerSkydive)
        XCTAssertEqual(bareNumeric.triggerProbability, 0.88, accuracy: 0.001)

        let tokenFallback = try LocalChatDecisionProvider.parseDecisionText(
            "IGNORE",
            context: DecisionContext(transcript: "好的，等一下"),
            config: config,
            latencyMs: 12,
            providerName: "test"
        )
        XCTAssertEqual(tokenFallback.route, .ignore)
    }

    func testSingleConfidencePromptResolutionThresholdAndConfigCompatibility() throws {
        // 1. Prompt resolution falls back cleanly to defaultDecisionPrompt on nil/blank and preserves custom prompt verbatim.
        XCTAssertEqual(DecisionPromptBuilder.resolvedInstruction(customPrompt: nil), DecisionPromptBuilder.defaultDecisionPrompt)
        XCTAssertEqual(DecisionPromptBuilder.resolvedInstruction(customPrompt: "  \n "), DecisionPromptBuilder.defaultDecisionPrompt)
        XCTAssertEqual(DecisionPromptBuilder.resolvedInstruction(customPrompt: "  自定义判断提示词  "), "自定义判断提示词")
        XCTAssertTrue(DecisionPromptBuilder.defaultDecisionPrompt.contains("Skydive"))

        // 2. Transcript passes straight through trimmed with no hardcoded wake-word regex stripping.
        XCTAssertEqual(
            DecisionPromptBuilder.cleanCommand("  Hey Skydive, open Terminal  "),
            "Hey Skydive, open Terminal"
        )
        XCTAssertEqual(DecisionPromptBuilder.cleanCommand("Skydive"), "Skydive")

        // 3. Single-confidence threshold boundary gating.
        XCTAssertEqual(DecisionPromptBuilder.route(for: 0.759, threshold: 0.76), .ignore)
        XCTAssertEqual(DecisionPromptBuilder.route(for: 0.76, threshold: 0.76), .triggerSkydive)
        XCTAssertEqual(DecisionPromptBuilder.route(for: 0.04, threshold: 0.62), .ignore)
        XCTAssertEqual(DecisionPromptBuilder.route(for: 0.95, threshold: 0.85), .triggerSkydive)

        // 4. DecisionConfig defaults stripWakePrefixes to false and stays Codable-compatible with legacy saved JSON.
        XCTAssertFalse(DecisionConfig().stripWakePrefixes)
        let legacyWithoutFlag = Data("{\"presetID\":\"openai-gpt-6-luna\"}".utf8)
        let decodedWithoutFlag = try JSONDecoder().decode(DecisionConfig.self, from: legacyWithoutFlag)
        XCTAssertFalse(decodedWithoutFlag.stripWakePrefixes)

        let legacyWithTrueFlag = Data("{\"presetID\":\"openai-gpt-6-luna\",\"stripWakePrefixes\":true}".utf8)
        let decodedWithTrueFlag = try JSONDecoder().decode(DecisionConfig.self, from: legacyWithTrueFlag)
        XCTAssertTrue(decodedWithTrueFlag.stripWakePrefixes)
    }

    // MARK: - ASR Providers & Binary Protocols

    func testVolcengineBinaryFrameRoundTripAndAudioOnlyRawRule() throws {
        let jsonPayload = Data("{\"request\":{\"model_name\":\"bigmodel\"}}".utf8)
        let fullFrame = VolcengineBinaryFrame.fullClientRequest(jsonPayload: jsonPayload, compress: false)
        let fullWire = try fullFrame.encode()
        XCTAssertEqual([UInt8](fullWire.prefix(4)), [0x11, 0x10, 0x10, 0x00])
        let decodedFull = try VolcengineBinaryFrame.decode(fullWire)
        XCTAssertEqual(decodedFull.messageType, .fullClientRequest)
        XCTAssertEqual(decodedFull.serialization, .json)
        XCTAssertEqual(decodedFull.payload, jsonPayload)

        // Audio-Only MUST use Raw serialization (0x00), never JSON (0x10).
        let pcmChunk = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06])
        let audioFrame = VolcengineBinaryFrame.audioOnlyRequest(pcmData: pcmChunk, isLast: false, compress: false)
        let audioWire = try audioFrame.encode()
        XCTAssertEqual([UInt8](audioWire.prefix(4)), [0x11, 0x20, 0x00, 0x00])
        XCTAssertEqual(audioWire[2] >> 4, 0x0, "Volcengine Audio-Only Byte 2 serialization must be Raw (0x0)")

        let finalAudioWire = try VolcengineBinaryFrame.audioOnlyRequest(pcmData: Data(), isLast: true).encode()
        XCTAssertEqual([UInt8](finalAudioWire.prefix(4)), [0x11, 0x22, 0x00, 0x00])

        // Sequenced Gzipped Full Server Response round-trip.
        let serverJSON = Data("{\"result\":{\"text\":\"打开日历\",\"utterances\":[{\"text\":\"打开日历\",\"definite\":true}]}}".utf8)
        let serverFrame = VolcengineBinaryFrame(
            messageType: .fullServerResponse,
            flags: 0x3,
            serialization: .json,
            compression: .gzip,
            sequence: -1,
            payload: serverJSON
        )
        let serverWire = try serverFrame.encode()
        let decodedServer = try VolcengineBinaryFrame.decode(serverWire)
        XCTAssertEqual(decodedServer.messageType, .fullServerResponse)
        XCTAssertEqual(decodedServer.sequence, -1)
        XCTAssertEqual(decodedServer.compression, .gzip)
        XCTAssertEqual(decodedServer.payload, serverJSON)
    }

    func testVolcengineFlashRESTDualAndSingleAuthHeaders() async throws {
        let mockID = UUID().uuidString
        defer { MockHTTPProtocol.unregister(id: mockID) }

        MockHTTPProtocol.register(id: mockID) { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Api-App-Key"), "app-123")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Api-Access-Key"), "acc-456")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Api-Resource-Id"), "volc.bigasr.auc_turbo")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Api-Sequence"), "-1")

            let url = try XCTUnwrap(request.url)
            let headers = [
                "Content-Type": "application/json",
                "X-Api-Status-Code": "20000000",
                "X-Api-Message": "Success",
            ]
            let body = """
            {"result":{"text":"帮我打开备忘录","utterances":[{"text":"帮我打开备忘录","definite":true}]}}
            """
            return (makeHTTPResponse(url: url, statusCode: 200, headers: headers), Data(body.utf8))
        }

        let secrets = InMemorySecretStore([
            "VOLCENGINE_APP_KEY": "app-123",
            "VOLCENGINE_ACCESS_KEY": "acc-456",
        ])
        let config = ASRConfig(
            presetID: "volcengine-flash",
            mode: .online,
            protocolKind: .volcengineFlashREST,
            endpoint: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash",
            modelID: "bigmodel",
            resourceID: "volc.bigasr.auc_turbo",
            keychainAccount: "VOLCENGINE_APP_KEY",
            secondaryKeychainAccount: "VOLCENGINE_ACCESS_KEY"
        )
        let provider = VolcengineASRProvider(
            config: config,
            secrets: secrets,
            session: MockHTTPProtocol.makeSession(id: mockID)
        )
        let result = try await provider.transcribe(SpeechSegment(samples: [0.0, 0.1, -0.1, 0.0]))
        XCTAssertEqual(result.text, "帮我打开备忘录")

        // Also check single-key mode builds X-Api-Key header.
        let singleKeyProvider = VolcengineASRProvider(
            config: ASRConfig(
                protocolKind: .volcengineStreamingWS,
                resourceID: "volc.seedasr.sauc.duration",
                keychainAccount: "VOLCENGINE_API_KEY",
                secondaryKeychainAccount: nil
            ),
            secrets: InMemorySecretStore(["VOLCENGINE_API_KEY": "single-key-xyz"])
        )
        let headers = try singleKeyProvider.buildAuthHeaders(resourceID: "volc.seedasr.sauc.duration")
        XCTAssertEqual(headers["X-Api-Key"], "single-key-xyz")
        XCTAssertNil(headers["X-Api-App-Key"])
    }

    func testOpenAIASRRESTMultipartAndRealtimeWireProtocol() async throws {
        let mockID = UUID().uuidString
        defer { MockHTTPProtocol.unregister(id: mockID) }

        MockHTTPProtocol.register(id: mockID) { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-openai")
            let contentType = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
            XCTAssertTrue(contentType.hasPrefix("multipart/form-data; boundary="))
            let bodyText = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
            XCTAssertTrue(bodyText.contains("name=\"model\"\r\n\r\ngpt-transcribe"))
            XCTAssertTrue(bodyText.contains("filename=\"audio.wav\""))

            let reply = "{\"text\":\"Hey Skydive, please open Safari and check my calendar.\",\"languages\":[{\"code\":\"en\"}],\"usage\":{\"type\":\"duration\",\"seconds\":5}}"
            return (makeHTTPResponse(url: try XCTUnwrap(request.url)), Data(reply.utf8))
        }

        let provider = OpenAIASRProvider(
            config: ASRConfig(
                protocolKind: .openAIREST,
                endpoint: "https://api.openai.com/v1/audio/transcriptions",
                modelID: "gpt-transcribe",
                keychainAccount: "OPENAI_API_KEY"
            ),
            secrets: InMemorySecretStore(["OPENAI_API_KEY": "test-openai"]),
            session: MockHTTPProtocol.makeSession(id: mockID)
        )
        let result = try await provider.transcribe(SpeechSegment(samples: [0.0, 0.2, -0.2, 0.0]))
        XCTAssertEqual(result.text, "Hey Skydive, please open Safari and check my calendar.")
        XCTAssertEqual(result.language, "en")

        // Also verify legacy string array `["zh"]` continues to decode cleanly.
        let legacyMockID = UUID().uuidString
        defer { MockHTTPProtocol.unregister(id: legacyMockID) }
        MockHTTPProtocol.register(id: legacyMockID) { request in
            let reply = "{\"text\":\"打开日历\",\"languages\":[\"zh\"]}"
            return (makeHTTPResponse(url: try XCTUnwrap(request.url)), Data(reply.utf8))
        }
        let legacyProvider = OpenAIASRProvider(
            config: ASRConfig(
                protocolKind: .openAIREST,
                endpoint: "https://api.openai.com/v1/audio/transcriptions",
                modelID: "gpt-transcribe",
                keychainAccount: "OPENAI_API_KEY"
            ),
            secrets: InMemorySecretStore(["OPENAI_API_KEY": "test-openai"]),
            session: MockHTTPProtocol.makeSession(id: legacyMockID)
        )
        let legacyResult = try await legacyProvider.transcribe(SpeechSegment(samples: [0.0, 0.1]))
        XCTAssertEqual(legacyResult.text, "打开日历")
        XCTAssertEqual(legacyResult.language, "zh")

        // Verify Realtime URL strips `?model=` and enforces `?intent=transcription`.
        let validatedURL = try OpenAIASRProvider.validatedRealtimeURL(
            from: "wss://api.openai.com/v1/realtime?model=gpt-live-transcribe"
        )
        XCTAssertEqual(validatedURL.absoluteString, "wss://api.openai.com/v1/realtime?intent=transcription")

        let sessionUpdate = try OpenAIASRProvider.makeRealtimeSessionUpdateJSON(
            modelID: "gpt-live-transcribe",
            sampleRate: 24_000
        )
        XCTAssertTrue(sessionUpdate.contains("\"rate\":24000"))
        XCTAssertTrue(sessionUpdate.contains("\"model\":\"gpt-live-transcribe\""))

        let delta = try OpenAIASRProvider.parseRealtimeServerEvent(
            "{\"type\":\"conversation.item.input_audio_transcription.delta\",\"delta\":\"Hey \"}",
            providerName: "OpenAI"
        )
        XCTAssertEqual(delta?.text, "Hey ")
        XCTAssertEqual(delta?.isFinal, false)

        let completed = try OpenAIASRProvider.parseRealtimeServerEvent(
            "{\"type\":\"conversation.item.input_audio_transcription.completed\",\"transcript\":\"Hey Skydive\"}",
            providerName: "OpenAI"
        )
        XCTAssertEqual(completed?.text, "Hey Skydive")
        XCTAssertEqual(completed?.isFinal, true)
    }

    func testDashScopeGeminiAndLocalASRProviders() async throws {
        let mockID = UUID().uuidString
        defer { MockHTTPProtocol.unregister(id: mockID) }

        MockHTTPProtocol.register(id: mockID) { request in
            let url = try XCTUnwrap(request.url)
            if url.absoluteString.contains("aliyuncs.com") {
                let body = "{\"output\":{\"choices\":[{\"message\":{\"content\":[{\"text\":\"打开终端\"}]}}]}}"
                return (makeHTTPResponse(url: url), Data(body.utf8))
            }
            if url.absoluteString.contains("googleapis.com") {
                XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "gem-key")
                let body = "{\"outputs\":[{\"type\":\"text\",\"text\":\"Check email\"}]}"
                return (makeHTTPResponse(url: url), Data(body.utf8))
            }
            // Local ASR runtime response
            let body = "{\"text\":\"打开浏览器\",\"language\":\"zh\",\"audio_tags\":[\"NEUTRAL\",\"Speech\"]}"
            return (makeHTTPResponse(url: url), Data(body.utf8))
        }

        let session = MockHTTPProtocol.makeSession(id: mockID)
        let secrets = InMemorySecretStore([
            "DASHSCOPE_API_KEY": "dash-key",
            "GEMINI_API_KEY": "gem-key",
        ])
        let segment = SpeechSegment(samples: [0.0, 0.1, -0.1, 0.0])

        let dashProvider = DashScopeASRProvider(
            config: ASRConfig(
                protocolKind: .dashScopeREST,
                endpoint: "https://{WorkspaceId}.cn-beijing.maas.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation",
                modelID: "qwen3-asr-flash",
                workspaceID: "ws-demo",
                keychainAccount: "DASHSCOPE_API_KEY"
            ),
            secrets: secrets,
            session: session
        )
        let dashRes = try await dashProvider.transcribe(segment)
        XCTAssertEqual(dashRes.text, "打开终端")

        let geminiProvider = GeminiTranscribeProvider(
            config: ASRConfig(
                protocolKind: .geminiTranscribeREST,
                endpoint: "https://generativelanguage.googleapis.com/v1beta/interactions",
                modelID: "gemini-3.5-transcribe",
                keychainAccount: "GEMINI_API_KEY"
            ),
            secrets: secrets,
            session: session
        )
        let gemRes = try await geminiProvider.transcribe(segment)
        XCTAssertEqual(gemRes.text, "Check email")

        let localProvider = LocalASRProvider(
            config: ASRConfig(
                mode: .local,
                protocolKind: .localSherpaSenseVoice,
                endpoint: "http://127.0.0.1:8765/v1/audio/transcriptions",
                modelID: "sensevoice-small",
                autoManageLocalRuntime: false
            ),
            supervisor: nil,
            session: session
        )
        let localRes = try await localProvider.transcribe(segment)
        XCTAssertEqual(localRes.text, "打开浏览器")
        XCTAssertEqual(localRes.language, "zh")
        XCTAssertEqual(localRes.audioTags, ["NEUTRAL", "Speech"])
    }

    func testFactoriesCoverEveryProtocolKind() throws {
        let secrets = InMemorySecretStore()
        let asrFactory = ASRProviderFactory()
        for kind in ASRProtocolKind.allCases {
            let config = ASRConfig(mode: kind.mode, protocolKind: kind, endpoint: "https://example.com", modelID: "test")
            let provider = try asrFactory.makeProvider(config: config, secrets: secrets)
            XCTAssertEqual(provider.protocolKind, kind)
        }

        let decisionFactory = DecisionProviderFactory()
        for kind in DecisionProtocolKind.allCases {
            let config = DecisionConfig(mode: kind.mode, protocolKind: kind, endpoint: "https://example.com", modelID: "test")
            let provider = try decisionFactory.makeProvider(config: config, secrets: secrets)
            XCTAssertEqual(provider.protocolKind, kind)
        }
    }

    func testAuditRegressionsLocalURLCloudflareAccountAndCancellation() async throws {
        // 1. LocalASRProvider derives URL from custom localRuntimeURL when endpoint equals default preset URL.
        let customLocalConfig = ASRConfig(
            mode: .local,
            protocolKind: .localSherpaSenseVoice,
            endpoint: "http://127.0.0.1:8765/v1/audio/transcriptions",
            modelID: "sensevoice-small",
            localRuntimeURL: "http://127.0.0.1:9999",
            autoManageLocalRuntime: false
        )
        let localProvider = LocalASRProvider(config: customLocalConfig)
        XCTAssertEqual(
            try localProvider.resolvedTranscriptionURL().absoluteString,
            "http://127.0.0.1:9999/v1/audio/transcriptions"
        )

        // 2. Cloudflare Clef with empty endpoint and empty account ID throws invalidEndpoint instead of malformed URL.
        let cfProvider = SystemOneDecisionProvider(
            config: DecisionConfig(
                mode: .cloud,
                protocolKind: .cloudflareClef,
                endpoint: "",
                modelID: "clef-flash",
                cloudflareAccountID: nil,
                keychainAccount: "CLOUDFLARE_AUTH_TOKEN"
            ),
            secrets: InMemorySecretStore(["CLOUDFLARE_AUTH_TOKEN": "cf-token"])
        )
        do {
            _ = try await cfProvider.decide(DecisionContext(transcript: "Open Safari"))
            XCTFail("Expected invalidEndpoint when Cloudflare account ID is missing")
        } catch DecisionProviderError.invalidEndpoint {
            // expected
        }

        // 3. Cancelled HTTP requests rethrow CancellationError directly in both ASR and Decision helpers.
        let mockID = UUID().uuidString
        defer { MockHTTPProtocol.unregister(id: mockID) }
        MockHTTPProtocol.register(id: mockID) { _ in
            throw URLError(.cancelled)
        }
        let session = MockHTTPProtocol.makeSession(id: mockID)
        let cancelledDecision = OpenAIDecisionProvider(
            config: DecisionConfig(keychainAccount: "OPENAI_API_KEY"),
            secrets: InMemorySecretStore(["OPENAI_API_KEY": "k"]),
            session: session
        )
        do {
            _ = try await cancelledDecision.decide(DecisionContext(transcript: "Open Notes"))
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // expected
        }

        let cancelledASR = OpenAIASRProvider(
            config: ASRConfig(protocolKind: .openAIREST, keychainAccount: "OPENAI_API_KEY"),
            secrets: InMemorySecretStore(["OPENAI_API_KEY": "k"]),
            session: session
        )
        do {
            _ = try await cancelledASR.transcribe(SpeechSegment(samples: [0.0, 0.1]))
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // expected
        }
    }

    func testLocalASRProcessEnvironmentSanitizesDeadProxiesAndMapsExtras() {
        let fakeHome = "/tmp/alwaysdive-test-home"
        let fakeVenv = "\(fakeHome)/Library/Caches/AlwaysDive/local-asr-venv"
        let rawEnv: [String: String] = [
            "HTTP_PROXY": "http://127.0.0.1:61222",
            "HTTPS_PROXY": "http://127.0.0.1:7890",
            "SSL_CERT_FILE": "/nonexistent/proxy_cert_dead.pem",
            "REQUESTS_CA_BUNDLE": "/nonexistent/ca.pem",
            "PATH": "/usr/bin:/bin",
        ]

        let sanitized = LocalASRProcessEnvironment.sanitizedEnvironment(
            base: rawEnv,
            venvPath: fakeVenv,
            homePath: fakeHome,
            proxyReachabilityCheck: { _, port in port == 7890 }
        )

        XCTAssertNil(sanitized["HTTP_PROXY"], "Dead localhost proxy port must be stripped")
        XCTAssertEqual(sanitized["HTTPS_PROXY"], "http://127.0.0.1:7890", "Live localhost proxy must be preserved")
        XCTAssertNil(sanitized["SSL_CERT_FILE"], "Missing CA file must be stripped")
        XCTAssertNil(sanitized["REQUESTS_CA_BUNDLE"], "Missing CA bundle must be stripped")
        XCTAssertEqual(sanitized["UV_PROJECT_ENVIRONMENT"], fakeVenv)
        XCTAssertEqual(sanitized["PYTHONDONTWRITEBYTECODE"], "1")
        XCTAssertTrue(sanitized["NO_PROXY", default: ""].contains("127.0.0.1"))
        XCTAssertTrue(sanitized["PATH", default: ""].contains("/opt/homebrew/bin"))
        XCTAssertTrue(sanitized["PATH", default: ""].contains("\(fakeHome)/.local/bin"))

        XCTAssertEqual(LocalASRProcessEnvironment.requiredExtras(for: "sensevoice-small"), ["sherpa"])
        XCTAssertEqual(LocalASRProcessEnvironment.requiredExtras(for: "qwen3-asr-0.6b"), ["sherpa", "mlx"])
        XCTAssertEqual(LocalASRProcessEnvironment.requiredExtras(for: "fun-asr-nano"), ["sherpa", "mlx"])

        let summary = LocalASRProcessEnvironment.summarizeFailure(
            stage: "Local ASR dependency setup",
            exitCode: 2,
            logTail: "error: Failed to download\n  cause: Connection refused (os error 61)\n  cause: tunnel error"
        )
        XCTAssertTrue(summary.contains("proxy") || summary.contains("network"))
    }

    func testLoopbackProxyBypassAndOccupiedPortFallback() async throws {
        // 1. Loopback URLs bypass system proxy via explicit empty connectionProxyDictionary.
        let loopbackURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/health"))
        let resolvedLocal = ASRHTTPHelpers.effectiveSession(for: loopbackURL, preferred: .shared)
        XCTAssertFalse(resolvedLocal === URLSession.shared)
        let proxyDict = try XCTUnwrap(resolvedLocal.configuration.connectionProxyDictionary)
        XCTAssertTrue(proxyDict.isEmpty, "Loopback session must explicitly disable system proxies")

        let localhostURL = try XCTUnwrap(URL(string: "http://localhost:11434/api/chat"))
        XCTAssertTrue(ASRHTTPHelpers.effectiveSession(for: localhostURL, preferred: .shared) === resolvedLocal)

        let remoteURL = try XCTUnwrap(URL(string: "https://api.openai.com/v1/decisions"))
        XCTAssertTrue(ASRHTTPHelpers.effectiveSession(for: remoteURL, preferred: .shared) === URLSession.shared)

        let injected = URLSession(configuration: .ephemeral)
        XCTAssertTrue(ASRHTTPHelpers.effectiveSession(for: loopbackURL, preferred: injected) === injected)

        // 2. Non-AlwaysDive service string is rejected by LocalRuntimeHealth.isHealthy.
        XCTAssertFalse(LocalRuntimeHealth(status: "ok", service: "unrelated-server").isHealthy)
        XCTAssertTrue(LocalRuntimeHealth(status: "ok", service: "alwaysdive-local-asr").isHealthy)

        // 3. Spin up a dummy TCP listener on 127.0.0.1:0 to simulate port collision.
        let listener = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listener, 0)
        defer { Darwin.close(listener) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        XCTAssertEqual(Darwin.inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr), 1)
        let bindOK = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(listener, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindOK, 0)
        XCTAssertEqual(Darwin.listen(listener, 4), 0)

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameOK = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(listener, sockPtr, &addrLen)
            }
        }
        XCTAssertEqual(nameOK, 0)
        let occupiedPort = Int(UInt16(bigEndian: boundAddr.sin_port))
        XCTAssertGreaterThan(occupiedPort, 0)

        XCTAssertFalse(LocalASRProcessEnvironment.canBindLoopbackPort(occupiedPort, host: "127.0.0.1"))
        let fallbackPort = try XCTUnwrap(
            LocalASRProcessEnvironment.selectAvailableLoopbackPort(preferred: occupiedPort, host: "127.0.0.1")
        )
        XCTAssertNotEqual(fallbackPort, occupiedPort)
        XCTAssertTrue(LocalASRProcessEnvironment.canBindLoopbackPort(fallbackPort, host: "127.0.0.1"))

        let supervisor = LocalASRSupervisor(baseURL: "http://127.0.0.1:\(occupiedPort)")
        let chosenLaunchURL = await supervisor.resolveLaunchBaseURL(useEphemeralFallback: false)
        XCTAssertNotEqual(chosenLaunchURL, "http://127.0.0.1:\(occupiedPort)")
        XCTAssertTrue(chosenLaunchURL.hasPrefix("http://127.0.0.1:"))
    }
}
