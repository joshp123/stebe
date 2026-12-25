import Foundation

// Live OS-backed service adapters wired exclusively via `provide live`.

public struct LiveClock: Clock {
    public init() {}

    public func nowIso() -> String {
        Date.now.ISO8601Format()
    }
}

public struct FilePersistence: Persistence {
    public let url: URL?

    public init(url: URL? = FilePersistence.defaultPersistenceURL()) {
        self.url = url
    }

    public static func defaultPersistenceURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let bundleId = Bundle.main.bundleIdentifier ?? "dev.stebe.sample.AppleReminders"
        return base.appendingPathComponent(bundleId, isDirectory: true).appendingPathComponent("reminders.json")
    }

    public func loadCatalog() throws -> RemindersCatalog? {
        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(RemindersCatalog.self, from: data)
    }

    public func saveCatalog(catalog: RemindersCatalog) throws {
        guard let url else { return }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(catalog)
        try data.write(to: url, options: .atomic)
    }
}
