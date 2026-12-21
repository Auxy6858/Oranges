import Foundation

public struct BottleManager: Sendable {
    public let paths: OrangesPaths

    private static let dx9AppIDs: Set<String> = [
        "17410", // Mirror's Edge (2008, 32-bit DirectX 9)
    ]

    public init(paths: OrangesPaths = OrangesPaths()) {
        self.paths = paths
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public func loadGlobalConfig() -> GlobalConfig {
        guard let data = try? Data(contentsOf: paths.globalConfigFile),
              let config = try? makeDecoder().decode(GlobalConfig.self, from: data) else {
            return GlobalConfig()
        }
        return config
    }

    public func saveGlobalConfig(_ config: GlobalConfig) throws {
        try paths.ensureBaseDirectories()
        let data = try makeEncoder().encode(config)
        try data.write(to: paths.globalConfigFile, options: .atomic)
    }

    public func bottleExists(id: String) -> Bool {
        FileManager.default.fileExists(atPath: paths.bottleDirectory(for: id).path)
    }

    public func loadBottle(id: String) -> BottleConfig? {
        guard let data = try? Data(contentsOf: paths.bottleConfigFile(for: id)) else { return nil }
        return try? makeDecoder().decode(BottleConfig.self, from: data)
    }

    public func saveBottle(_ config: BottleConfig) throws {
        try paths.ensureBaseDirectories()
        let dir = paths.bottleDirectory(for: config.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try makeEncoder().encode(config)
        try data.write(to: paths.bottleConfigFile(for: config.id), options: .atomic)
    }

    @discardableResult
    public func ensureBottle(
        for game: SteamGame,
        overrideRunner: HostRunner? = nil,
        overrideGraphics: GraphicsBackend? = nil
    ) throws -> (config: BottleConfig, created: Bool) {
        let id = game.bottleID
        if var existing = loadBottle(id: id) {
            if applyOverrides(&existing, runner: overrideRunner, graphics: overrideGraphics) {
                try saveBottle(existing)
            }
            return (existing, false)
        }

        let global = loadGlobalConfig()
        let isDX9 = Self.dx9AppIDs.contains(game.appID)
        let gptkAvailable = GPTKImporter(paths: paths).isImported()
        let defaultBackend: GraphicsBackend = isDX9
            ? .dxvk
            : (gptkAvailable ? .d3dmetal : global.defaultGraphics)

        let config = BottleConfig(
            id: id,
            name: game.name,
            steamAppID: game.appID,
            runner: overrideRunner ?? global.defaultRunner,
            graphics: overrideGraphics ?? defaultBackend,
            sync: global.defaultSync,
            enableMetalFX: !isDX9
        )
        try saveBottle(config)
        return (config, true)
    }

    @discardableResult
    public func ensureBottle(
        forExecutable exeURL: URL,
        customID: String? = nil,
        overrideRunner: HostRunner? = nil,
        overrideGraphics: GraphicsBackend? = nil
    ) throws -> (config: BottleConfig, created: Bool) {
        let rawName = exeURL.deletingPathExtension().lastPathComponent
        let id = customID ?? "app-\(Self.slugify(rawName))"

        if var existing = loadBottle(id: id) {
            if applyOverrides(&existing, runner: overrideRunner, graphics: overrideGraphics) {
                try saveBottle(existing)
            }
            return (existing, false)
        }

        let global = loadGlobalConfig()
        let gptkAvailable = GPTKImporter(paths: paths).isImported()
        let chosenGraphics = overrideGraphics ?? (gptkAvailable ? .d3dmetal : global.defaultGraphics)

        let config = BottleConfig(
            id: id,
            name: rawName,
            executablePath: exeURL.path,
            runner: overrideRunner ?? global.defaultRunner,
            graphics: chosenGraphics,
            sync: global.defaultSync
        )
        try saveBottle(config)
        return (config, true)
    }

    public func listBottles() -> [BottleConfig] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: paths.bottlesDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return items
            .compactMap { loadBottle(id: $0.lastPathComponent) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func deleteBottle(id: String) throws {
        guard !id.isEmpty, !id.contains("/"), !id.contains("..") else {
            throw OrangesError.invalidBottleID(id)
        }
        let dir = paths.bottleDirectory(for: id)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    public static func slugify(_ input: String) -> String {
        let mapped = input.lowercased().unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : "-"
        }
        var slug = String(mapped)
        while slug.contains("--") {
            slug = slug.replacingOccurrences(of: "--", with: "-")
        }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return slug.isEmpty ? "game" : slug
    }

    private func applyOverrides(
        _ config: inout BottleConfig,
        runner: HostRunner?,
        graphics: GraphicsBackend?
    ) -> Bool {
        var changed = false
        if let runner, config.runner != runner {
            config.runner = runner
            changed = true
        }
        if let graphics, config.graphics != graphics {
            config.graphics = graphics
            changed = true
        }
        return changed
    }
}
