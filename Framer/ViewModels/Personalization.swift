import Foundation
import Observation

actor PreferenceStore {
    struct Record: Codable {
        var version = 1
        var profile: PhotographyProfile
    }

    private let directory: URL?
    private var seen = Set<Int>()

    init(directory: URL? = nil) { self.directory = directory }

    private func path(create: Bool) throws -> URL {
        let manager = FileManager.default
        let root = try directory ?? manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: create)
        var folder = root.appendingPathComponent("LocalPreferences", isDirectory: true)
        if create {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        }
        return folder.appendingPathComponent("photography.json")
    }

    func load() throws -> PhotographyProfile {
        let url = try path(create: false)
        guard FileManager.default.fileExists(atPath: url.path) else { return .init() }
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16_384 else {
            return .init()
        }
        let bytes = try Data(contentsOf: url)
        // No older released schema exists. Unsupported or invalid data is neutral.
        guard let record = try? JSONDecoder().decode(Record.self, from: bytes),
              record.version == 1, record.profile.valid else { return .init() }
        return record.profile
    }

    func erase() throws {
        seen.removeAll()
        let url = try path(create: false)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    // Ephemeral, process-random keys. Suppress both the source and its exported
    // copy on re-open without maintaining an on-disk photo index.
    func record(_ signal: PreferenceSignal, source: Int, output: Int, now: Double) throws -> PhotographyProfile {
        var profile = try load()
        if seen.contains(source) || seen.contains(output) {
            seen.insert(source)
            seen.insert(output)
            return profile
        }
        profile.learn(signal, now: now)
        let data = try JSONEncoder().encode(Record(profile: profile))
        try data.write(to: path(create: true), options: [.atomic, .completeFileProtection])
        seen.insert(source)
        seen.insert(output)
        return profile
    }
}

@MainActor @Observable
final class Personalization {
    private let defaults: UserDefaults
    private let store: PreferenceStore
    private static let key = "photography.personalization.enabled"
    private(set) var enabled: Bool
    private(set) var profile = PhotographyProfile()
    private(set) var error: String?
    private var generation = UUID()
    var ticket: UUID? { enabled ? generation : nil }
    @ObservationIgnored private var tail: Task<Void, Never>?

    init(defaults: UserDefaults, store: PreferenceStore) {
        self.defaults = defaults
        self.store = store
        enabled = defaults.bool(forKey: Self.key)
        if enabled { reload() }
    }

    // Order writes and erasure even when tasks have not yet reached the actor.
    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task(priority: .utility) {
            await previous?.value
            await work()
        }
    }

    func waitForUpdates() async { await tail?.value }

    private func reload() {
        let token = generation
        enqueue {
            do {
                let value = try await self.store.load()
                if token == self.ticket { self.profile = value }
            } catch {
                if token == self.ticket { self.error = "Couldn’t read preferences. Try again after unlocking your phone." }
            }
        }
    }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        generation = UUID()
        enabled = value
        defaults.set(value, forKey: Self.key)
        profile = PhotographyProfile()
        error = nil
        if value { reload() }
    }

    func reset() {
        setEnabled(false)
        generation = UUID()
        error = nil
        enqueue {
            do { try await self.store.erase() }
            catch { self.error = "Couldn’t erase preferences. Unlock your phone and try resetting again." }
        }
    }

    func accept(_ signal: PreferenceSignal, ticket: UUID?, source: Data, output: Data,
                now: Double = Date().timeIntervalSince1970) {
        guard let ticket, ticket == self.ticket, signal.span != nil || !signal.edits.isEmpty else { return }
        // Sample a fixed number of bytes after save. Never queue encoded data.
        let inputKey = Self.key(for: source), outputKey = Self.key(for: output)
        enqueue {
            guard ticket == self.ticket else { return }
            do {
                let result = try await self.store.record(signal, source: inputKey, output: outputKey, now: now)
                if ticket == self.ticket { self.profile = result }
            } catch {
                if ticket == self.ticket { self.error = "Couldn’t save preferences on this iPhone." }
            }
        }
    }

    private static func key(for data: Data) -> Int {
        var hash = Hasher()
        hash.combine(data.count)
        let count = min(data.count, 64)
        for i in 0..<count {
            hash.combine(data[data.startIndex + i * data.count / count])
        }
        return hash.finalize()
    }
}
