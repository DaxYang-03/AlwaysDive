import AlwaysDiveCore
import Foundation

/// Translates internal Swift and network errors into short, plain Chinese messages.
enum UserFacingErrorFormatter {
    static func format(_ error: Error) -> String {
        format(rawMessage: error.localizedDescription)
    }

    static func format(rawMessage: String) -> String {
        let trimmed = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "操作未完成，请稍后重试"
        }

        let lower = trimmed.lowercased()

        if lower.contains("missing api key")
            || lower.contains("401")
            || lower.contains("unauthorized")
            || lower.contains("invalid api key")
            || lower.contains("forbidden")
            || lower.contains("403") {
            return "请先填写有效的 API Key"
        }

        if lower.contains("11434")
            || lower.contains("ollama")
            || (lower.contains("could not connect") && lower.contains("127.0.0.1")) {
            return "无法连接本机 Ollama，请先确认 Ollama 已运行"
        }

        if lower.contains("locate 'uv'")
            || lower.contains("uv binary")
            || lower.contains("could not locate uv") {
            return "未找到 uv 工具，请先安装 uv 后重试"
        }

        if lower.contains("exited early")
            || lower.contains("local runtime")
            || lower.contains("local asr")
            || lower.contains("localruntimeunavailable")
            || lower.contains("missing required backend") {
            return "本地语音环境未能启动，请检查网络或重试"
        }

        if lower.contains("download")
            || lower.contains("huggingface")
            || lower.contains("github")
            || lower.contains("ssl") {
            return "模型下载失败，请检查网络后重试"
        }

        if lower.contains("timed out") || lower.contains("timeout") {
            return "连接超时，请稍后重试"
        }

        if lower.contains("microphone") || lower.contains("permissiondenied") {
            return "未获得麦克风权限，请在系统设置中开启"
        }

        if lower.contains("accessibility") {
            return "需要辅助功能权限才能唤起 Skydive"
        }

        if lower.contains("account") && lower.contains("cloudflare") {
            return "请先填写 Cloudflare Account ID"
        }

        if lower.contains("invalid") && lower.contains("endpoint") {
            return "接口地址格式无效，请检查后重试"
        }

        if lower.contains("network")
            || lower.contains("offline")
            || lower.contains("host")
            || lower.contains("connection")
            || lower.contains("http ") {
            return "网络请求失败，请检查网络连接后重试"
        }

        if containsChineseCharacters(trimmed)
            && !lower.contains("error")
            && !lower.contains("exception") {
            return trimmed
        }

        return "操作未完成，请稍后重试"
    }

    private static func containsChineseCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
        }
    }

    static func conciseTroubleshootingHint(for error: Error) -> String? {
        let lower = error.localizedDescription.lowercased()
        if lower.contains("uv") {
            return "请确认本机已安装 uv（例如通过 Homebrew 安装），然后点击重试。"
        }
        if lower.contains("timeout") || lower.contains("timed out") {
            return "首次准备离线模型需要下载权重文件，网络较慢时可稍后再试。"
        }
        if lower.contains("11434") || lower.contains("ollama") {
            return "本地判断模型依赖本机 Ollama，请启动 Ollama 并确认已拉取对应模型。"
        }
        return nil
    }
}
