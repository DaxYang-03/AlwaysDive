import Foundation

/// Minimal, zero-dependency command-line flag parser for AlwaysDiveCLI.
struct CLIArguments: Sendable {
    let command: String?
    let values: [String: String]
    let flags: Set<String>
    let positionals: [String]

    static func parse(_ args: [String]) -> CLIArguments {
        let dropped = Array(args.dropFirst())
        guard let first = dropped.first else {
            return CLIArguments(command: nil, values: [:], flags: [], positionals: [])
        }

        if first == "-h" || first == "--help" {
            return CLIArguments(command: "help", values: [:], flags: ["help"], positionals: [])
        }

        let command = first
        var values: [String: String] = [:]
        var flags: Set<String> = []
        var positionals: [String] = []

        var index = 1
        while index < dropped.count {
            let token = dropped[index]
            if token.hasPrefix("--") {
                let raw = String(token.dropFirst(2))
                if let eq = raw.firstIndex(of: "=") {
                    let key = String(raw[..<eq])
                    let val = String(raw[raw.index(after: eq)...])
                    values[key] = val
                } else if index + 1 < dropped.count && !dropped[index + 1].hasPrefix("--") {
                    values[raw] = dropped[index + 1]
                    index += 1
                } else {
                    flags.insert(raw)
                }
            } else if token == "-h" {
                flags.insert("help")
            } else {
                positionals.append(token)
            }
            index += 1
        }

        return CLIArguments(command: command, values: values, flags: flags, positionals: positionals)
    }

    func value(for key: String) -> String? {
        values[key]
    }

    func hasFlag(_ flag: String) -> Bool {
        flags.contains(flag)
    }
}

enum CLIError: Error, LocalizedError {
    case invalidUsage(String)
    case fileNotFound(String)
    case unknownPreset(kind: String, value: String)

    var errorDescription: String? {
        switch self {
        case .invalidUsage(let message):
            return message
        case .fileNotFound(let path):
            return "File not found: \(path)"
        case .unknownPreset(let kind, let value):
            return "Unknown \(kind) preset: '\(value)'. Run 'AlwaysDiveCLI list-presets' to see valid IDs."
        }
    }
}
