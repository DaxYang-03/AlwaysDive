import Foundation

/// Curated catalog of verified local and online ASR and Decision presets.
public enum PresetCatalog {
    public static let asrPresets: [ASRPreset] = [
        // Local lightweight ASR presets
        ASRPreset(
            id: "local-sensevoice-small",
            displayName: "SenseVoice-Small",
            mode: .local,
            protocolKind: .localSherpaSenseVoice,
            modelID: "sensevoice-small",
            defaultEndpoint: "http://127.0.0.1:8765/v1/audio/transcriptions",
            sampleRate: 16_000,
            estimatedMemoryMB: 450,
            summary: "离线运行，占用内存少，8 GB 内存的 Mac 也能流畅使用。",
            recommended: true
        ),
        ASRPreset(
            id: "local-qwen3-asr-0.6b",
            displayName: "Qwen3-ASR-0.6B",
            mode: .local,
            protocolKind: .localQwen3ASR,
            modelID: "qwen3-asr-0.6b",
            defaultEndpoint: "http://127.0.0.1:8765/v1/audio/transcriptions",
            sampleRate: 16_000,
            estimatedMemoryMB: 850,
            summary: "离线运行，中英混说和常用词识别更准确。",
            recommended: true
        ),
        ASRPreset(
            id: "local-fun-asr-nano",
            displayName: "Fun-ASR-Nano",
            mode: .local,
            protocolKind: .localFunASRNano,
            modelID: "fun-asr-nano",
            defaultEndpoint: "http://127.0.0.1:8765/v1/audio/transcriptions",
            sampleRate: 16_000,
            estimatedMemoryMB: 950,
            summary: "离线运行，适合带方言或背景噪音的环境。"
        ),
        ASRPreset(
            id: "local-whisper-turbo",
            displayName: "Whisper Turbo",
            mode: .local,
            protocolKind: .localWhisperTurbo,
            modelID: "whisper-large-v3-turbo",
            defaultEndpoint: "http://127.0.0.1:8765/v1/audio/transcriptions",
            sampleRate: 16_000,
            estimatedMemoryMB: 900,
            summary: "离线运行，支持多种语言快速识别。"
        ),

        // Online LLM-ASR presets
        ASRPreset(
            id: "openai-gpt-transcribe",
            displayName: "OpenAI",
            mode: .online,
            protocolKind: .openAIREST,
            modelID: "gpt-transcribe",
            defaultEndpoint: "https://api.openai.com/v1/audio/transcriptions",
            keychainKeyName: "OPENAI_API_KEY",
            sampleRate: 16_000,
            summary: "停顿后按短句识别，准确度高且费用较低。",
            recommended: true
        ),
        ASRPreset(
            id: "openai-gpt-live-transcribe",
            displayName: "OpenAI 实时",
            mode: .online,
            protocolKind: .openAIRealtimeWS,
            modelID: "gpt-live-transcribe",
            defaultEndpoint: "wss://api.openai.com/v1/realtime?intent=transcription",
            keychainKeyName: "OPENAI_API_KEY",
            sampleRate: 24_000,
            summary: "实时边说边识别，响应更快。"
        ),
        ASRPreset(
            id: "volcengine-flash",
            displayName: "豆包语音极速",
            mode: .online,
            protocolKind: .volcengineFlashREST,
            modelID: "bigmodel",
            defaultEndpoint: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash",
            resourceID: "volc.bigasr.auc_turbo",
            keychainKeyName: "VOLCENGINE_API_KEY",
            secondaryKeychainKeyName: "VOLCENGINE_ACCESS_KEY",
            sampleRate: 16_000,
            summary: "中文和中英混说识别快，适合短句口令。"
        ),
        ASRPreset(
            id: "volcengine-streaming",
            displayName: "豆包语音流式",
            mode: .online,
            protocolKind: .volcengineStreamingWS,
            modelID: "bigmodel",
            defaultEndpoint: "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel",
            resourceID: "volc.seedasr.sauc.duration",
            keychainKeyName: "VOLCENGINE_API_KEY",
            secondaryKeychainKeyName: "VOLCENGINE_ACCESS_KEY",
            sampleRate: 16_000,
            summary: "实时流式识别，适合较长口述内容。"
        ),
        ASRPreset(
            id: "dashscope-qwen3-asr-flash",
            displayName: "阿里云百炼",
            mode: .online,
            protocolKind: .dashScopeREST,
            modelID: "qwen3-asr-flash",
            defaultEndpoint: "https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation",
            keychainKeyName: "DASHSCOPE_API_KEY",
            sampleRate: 16_000,
            summary: "短句中文识别稳定，支持常用词优化。"
        ),
        ASRPreset(
            id: "dashscope-qwen3-asr-realtime",
            displayName: "阿里云百炼实时",
            mode: .online,
            protocolKind: .dashScopeRealtimeWS,
            modelID: "qwen3-asr-flash-realtime",
            defaultEndpoint: "wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=qwen3-asr-flash-realtime",
            keychainKeyName: "DASHSCOPE_API_KEY",
            sampleRate: 16_000,
            summary: "实时流式识别，适合连续口述。"
        ),
        ASRPreset(
            id: "gemini-3.5-transcribe",
            displayName: "Google Gemini",
            mode: .online,
            protocolKind: .geminiTranscribeREST,
            modelID: "gemini-3.5-transcribe",
            defaultEndpoint: "https://generativelanguage.googleapis.com/v1beta/interactions",
            keychainKeyName: "GEMINI_API_KEY",
            sampleRate: 16_000,
            summary: "使用 Google Gemini 识别多语言短语音。"
        ),
        ASRPreset(
            id: "mistral-voxtral-mini",
            displayName: "Mistral Voxtral",
            mode: .online,
            protocolKind: .mistralVoxtralREST,
            modelID: "voxtral-mini-transcribe",
            defaultEndpoint: "https://api.mistral.ai/v1/audio/transcriptions",
            keychainKeyName: "MISTRAL_API_KEY",
            sampleRate: 16_000,
            summary: "支持多语言的云端语音识别服务。"
        ),
        ASRPreset(
            id: "custom-openai-rest",
            displayName: "自定义兼容服务",
            mode: .online,
            protocolKind: .customOpenAIREST,
            modelID: "custom-asr",
            defaultEndpoint: "http://127.0.0.1:8000/v1/audio/transcriptions",
            keychainKeyName: "CUSTOM_ASR_API_KEY",
            sampleRate: 16_000,
            summary: "连接你自建或第三方的 OpenAI 兼容语音服务。"
        ),
        ASRPreset(
            id: "custom-realtime-ws",
            displayName: "自定义实时服务",
            mode: .online,
            protocolKind: .customRealtimeWS,
            modelID: "custom-realtime-asr",
            defaultEndpoint: "wss://api.openai.com/v1/realtime?intent=transcription",
            keychainKeyName: "CUSTOM_ASR_API_KEY",
            sampleRate: 16_000,
            summary: "连接自定义的实时流式语音识别服务。"
        ),
    ]

    public static let decisionPresets: [DecisionPreset] = [
        // Cloud native decision presets
        DecisionPreset(
            id: "openai-gpt-6-luna",
            displayName: "OpenAI",
            mode: .cloud,
            protocolKind: .openAIDecisions,
            modelID: "gpt-6-luna",
            defaultEndpoint: "https://api.openai.com/v1/decisions",
            keychainKeyName: "OPENAI_API_KEY",
            summary: "响应快，能准确区分对 Skydive 的指令和日常聊天。",
            recommended: true
        ),
        DecisionPreset(
            id: "gemini-decision-1",
            displayName: "Google Gemini",
            mode: .cloud,
            protocolKind: .geminiDecisions,
            modelID: "gemini-decision-1",
            defaultEndpoint: "https://generativelanguage.googleapis.com/v1beta/decisions",
            keychainKeyName: "GEMINI_API_KEY",
            summary: "Google 云端判断服务，响应快且误触发率低。",
            recommended: true
        ),
        DecisionPreset(
            id: "typesafe-jev-latest",
            displayName: "TypeSafe AI",
            mode: .cloud,
            protocolKind: .typeSafeJev,
            modelID: "jev-latest",
            defaultEndpoint: "https://api.typesafe.ai/v1/systemone",
            keychainKeyName: "TYPESAFE_API_KEY",
            summary: "专为语音唤起判断优化的云端服务。",
            recommended: true
        ),
        DecisionPreset(
            id: "cloudflare-clef-flash",
            displayName: "Cloudflare",
            mode: .cloud,
            protocolKind: .cloudflareClef,
            modelID: "@cf/cloudflare/clef-flash",
            defaultEndpoint: "https://api.cloudflare.com/client/v4/accounts/{ACCOUNT_ID}/ai/run/@cf/cloudflare/clef-flash",
            keychainKeyName: "CLOUDFLARE_AUTH_TOKEN",
            summary: "运行在 Cloudflare 的轻量云端判断服务。"
        ),

        // Local decision presets
        DecisionPreset(
            id: "ollama-clef-flash",
            displayName: "Clef Flash（本地）",
            mode: .local,
            protocolKind: .ollamaSystemOne,
            modelID: "clef-flash",
            defaultEndpoint: "http://127.0.0.1:11434/v1/systemone",
            estimatedMemoryMB: 8192,
            summary: "通过本机 Ollama 离线判断，建议 16 GB 以上内存。"
        ),
        DecisionPreset(
            id: "local-qwen3.5-0.8b",
            displayName: "Qwen 3.5 0.8B（轻量）",
            mode: .local,
            protocolKind: .localChatGate,
            modelID: "qwen3.5:0.8b",
            defaultEndpoint: "http://127.0.0.1:11434/api/chat",
            estimatedMemoryMB: 900,
            summary: "通过本机 Ollama 离线运行，8 GB 内存即可使用。",
            recommended: true
        ),
        DecisionPreset(
            id: "local-qwen3.5-2b",
            displayName: "Qwen 3.5 2B（均衡）",
            mode: .local,
            protocolKind: .localChatGate,
            modelID: "qwen3.5:2b",
            defaultEndpoint: "http://127.0.0.1:11434/api/chat",
            estimatedMemoryMB: 1800,
            summary: "通过本机 Ollama 离线运行，中英文判断更稳。"
        ),
        DecisionPreset(
            id: "local-functiongemma-270m",
            displayName: "FunctionGemma 270M",
            mode: .local,
            protocolKind: .localChatGate,
            modelID: "functiongemma:270m",
            defaultEndpoint: "http://127.0.0.1:11434/api/chat",
            estimatedMemoryMB: 350,
            summary: "占用极低，适合以英文口令为主的场景。"
        ),
        DecisionPreset(
            id: "local-gemma4-4b",
            displayName: "Gemma 4 4B（高精度）",
            mode: .local,
            protocolKind: .localChatGate,
            modelID: "gemma4:4b",
            defaultEndpoint: "http://127.0.0.1:11434/api/chat",
            estimatedMemoryMB: 3300,
            summary: "复杂语境理解更好，建议 16 GB 以上内存。"
        ),
        DecisionPreset(
            id: "custom-systemone",
            displayName: "自定义本地服务",
            mode: .local,
            protocolKind: .customSystemOne,
            modelID: "custom-decision",
            defaultEndpoint: "http://127.0.0.1:11434/v1/systemone",
            keychainKeyName: "CUSTOM_DECISION_API_KEY",
            summary: "连接兼容的本机或私有判断服务地址。"
        ),
    ]

    public static func asrPreset(id: String) -> ASRPreset? {
        asrPresets.first { $0.id == id }
    }

    public static func asrPresets(mode: ASRMode) -> [ASRPreset] {
        asrPresets.filter { $0.mode == mode }
    }

    public static func decisionPreset(id: String) -> DecisionPreset? {
        decisionPresets.first { $0.id == id }
    }

    public static func decisionPresets(mode: DecisionMode) -> [DecisionPreset] {
        decisionPresets.filter { $0.mode == mode }
    }

    public static func makeASRConfig(from preset: ASRPreset) -> ASRConfig {
        ASRConfig(
            presetID: preset.id,
            mode: preset.mode,
            protocolKind: preset.protocolKind,
            endpoint: preset.defaultEndpoint,
            modelID: preset.modelID,
            languageHint: nil,
            hotwordsPrompt: "Skydive, ChatGPT, AlwaysDive, Safari, Terminal",
            resourceID: preset.resourceID,
            workspaceID: nil,
            sampleRate: preset.sampleRate,
            customHeaders: [:],
            timeoutSeconds: 15.0,
            localRuntimeURL: "http://127.0.0.1:8765",
            autoManageLocalRuntime: true,
            keychainAccount: preset.keychainKeyName,
            secondaryKeychainAccount: preset.secondaryKeychainKeyName
        )
    }

    public static func makeDecisionConfig(from preset: DecisionPreset) -> DecisionConfig {
        DecisionConfig(
            presetID: preset.id,
            mode: preset.mode,
            protocolKind: preset.protocolKind,
            endpoint: preset.defaultEndpoint,
            modelID: preset.modelID,
            triggerThreshold: 0.75,
            contextWindowSeconds: 15.0,
            waitMoreTimeoutSeconds: 2.5,
            cloudflareAccountID: nil,
            customSystemPrompt: nil,
            customHeaders: [:],
            timeoutSeconds: 10.0,
            keychainAccount: preset.keychainKeyName,
            stripWakePrefixes: false
        )
    }

    public static func applyASRPreset(id: String, to config: inout ASRConfig) {
        guard let preset = asrPreset(id: id) else { return }
        config.presetID = preset.id
        config.mode = preset.mode
        config.protocolKind = preset.protocolKind
        config.endpoint = preset.defaultEndpoint
        config.modelID = preset.modelID
        config.resourceID = preset.resourceID
        config.sampleRate = preset.sampleRate
        config.keychainAccount = preset.keychainKeyName
        config.secondaryKeychainAccount = preset.secondaryKeychainKeyName
    }

    public static func applyDecisionPreset(id: String, to config: inout DecisionConfig) {
        guard let preset = decisionPreset(id: id) else { return }
        config.presetID = preset.id
        config.mode = preset.mode
        config.protocolKind = preset.protocolKind
        config.endpoint = preset.defaultEndpoint
        config.modelID = preset.modelID
        config.keychainAccount = preset.keychainKeyName
    }
}
