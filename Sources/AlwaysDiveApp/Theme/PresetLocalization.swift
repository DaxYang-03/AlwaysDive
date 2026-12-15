import AlwaysDiveCore
import Foundation

/// Plain Chinese picker titles and on-demand info popover hints for ASR and Decision presets.
enum PresetLocalization {
    static func asrPickerTitle(for preset: ASRPreset) -> String {
        switch preset.id {
        case "local-sensevoice-small":
            return "SenseVoice-Small"
        case "local-qwen3-asr-0.6b":
            return "Qwen3-ASR-0.6B"
        case "local-fun-asr-nano":
            return "Fun-ASR-Nano"
        case "local-whisper-turbo":
            return "Whisper Turbo"
        case "openai-gpt-transcribe":
            return "OpenAI"
        case "openai-gpt-live-transcribe":
            return "OpenAI 实时"
        case "volcengine-flash":
            return "豆包语音极速"
        case "volcengine-streaming":
            return "豆包语音流式"
        case "dashscope-qwen3-asr-flash":
            return "阿里云百炼"
        case "dashscope-qwen3-asr-realtime":
            return "阿里云百炼实时"
        case "gemini-3.5-transcribe":
            return "Google Gemini"
        case "mistral-voxtral-mini":
            return "Mistral Voxtral"
        case "custom-openai-rest":
            return "自定义兼容服务"
        case "custom-realtime-ws":
            return "自定义实时服务"
        default:
            return preset.displayName
        }
    }

    static func asrHint(for preset: ASRPreset) -> String {
        switch preset.id {
        case "local-sensevoice-small":
            return "离线运行，占用内存少，8 GB 内存的 Mac 也能流畅使用。"
        case "local-qwen3-asr-0.6b":
            return "离线运行，中英混说和常用词识别更准确。"
        case "local-fun-asr-nano":
            return "离线运行，适合带方言或背景噪音的环境。"
        case "local-whisper-turbo":
            return "离线运行，支持多种语言快速识别。"
        case "openai-gpt-transcribe":
            return "停顿后按短句识别，准确度高且费用较低。"
        case "openai-gpt-live-transcribe":
            return "实时边说边识别，响应更快。"
        case "volcengine-flash":
            return "中文和中英混说识别快，适合短句口令。"
        case "volcengine-streaming":
            return "实时流式识别，适合较长口述内容。"
        case "dashscope-qwen3-asr-flash":
            return "短句中文识别稳定，支持常用词优化。"
        case "dashscope-qwen3-asr-realtime":
            return "实时流式识别，适合连续口述。"
        case "gemini-3.5-transcribe":
            return "使用 Google Gemini 识别多语言短语音。"
        case "mistral-voxtral-mini":
            return "支持多语言的云端语音识别服务。"
        case "custom-openai-rest":
            return "连接你自建或第三方的 OpenAI 兼容语音服务。"
        case "custom-realtime-ws":
            return "连接自定义的实时流式语音识别服务。"
        default:
            return preset.summary
        }
    }

    static func decisionPickerTitle(for preset: DecisionPreset) -> String {
        switch preset.id {
        case "openai-gpt-6-luna":
            return "OpenAI"
        case "gemini-decision-1":
            return "Google Gemini"
        case "typesafe-jev-latest":
            return "TypeSafe AI"
        case "cloudflare-clef-flash":
            return "Cloudflare"
        case "ollama-clef-flash":
            return "Clef Flash（本地）"
        case "local-qwen3.5-0.8b":
            return "Qwen 3.5 0.8B（轻量）"
        case "local-qwen3.5-2b":
            return "Qwen 3.5 2B（均衡）"
        case "local-functiongemma-270m":
            return "FunctionGemma 270M"
        case "local-gemma4-4b":
            return "Gemma 4 4B（高精度）"
        case "custom-systemone":
            return "自定义本地服务"
        default:
            return preset.displayName
        }
    }

    static func decisionHint(for preset: DecisionPreset) -> String {
        switch preset.id {
        case "openai-gpt-6-luna":
            return "响应快，能准确区分对 Skydive 的指令和日常聊天。"
        case "gemini-decision-1":
            return "Google 云端判断服务，响应快且误触发率低。"
        case "typesafe-jev-latest":
            return "专为语音唤起判断优化的云端服务。"
        case "cloudflare-clef-flash":
            return "运行在 Cloudflare 的轻量云端判断服务。"
        case "ollama-clef-flash":
            return "通过本机 Ollama 离线判断，建议 16 GB 以上内存，请先启动 Ollama。"
        case "local-qwen3.5-0.8b":
            return "通过本机 Ollama 离线运行，8 GB 内存即可使用，请先启动 Ollama。"
        case "local-qwen3.5-2b":
            return "通过本机 Ollama 离线运行，中英文判断更稳，请先启动 Ollama。"
        case "local-functiongemma-270m":
            return "通过本机 Ollama 离线运行，占用极低，适合以英文口令为主的场景。"
        case "local-gemma4-4b":
            return "通过本机 Ollama 离线运行，复杂语境理解更好，建议 16 GB 以上内存。"
        case "custom-systemone":
            return "连接兼容的本机或私有判断服务地址。"
        default:
            return preset.summary
        }
    }
}
