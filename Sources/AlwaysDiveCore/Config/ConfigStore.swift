import Foundation

/// Persists non-secret AppConfig JSON to ~/Library/Application Support/AlwaysDive/config.json.
public struct ConfigStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            self.fileURL = Self.defaultConfigURL()
        }
    }

    public static func defaultConfigURL() -> URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("AlwaysDive", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    /// Loads AppConfig if present; returns AppConfig.default if the file does not exist or fails to decode.
    public func load() -> AppConfig {
        do {
            return try loadOrThrow()
        } catch {
            return .default
        }
    }

    /// Loads AppConfig strictly, returning nil only if no config file exists yet.
    public func loadOrThrow() throws -> AppConfig {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .default
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        return try decoder.decode(AppConfig.self, from: data)
    }

    /// Atomically persists AppConfig as formatted JSON with sorted keys.
    public func save(_ config: AppConfig) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: fileURL, options: [.atomic])
    }
}
