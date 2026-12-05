import Foundation

/// External version IDs identify immutable builds. Only successful public
/// version labels are cached; no account, cookies or download responses persist.
@MainActor
final class VersionTitleCache {
    private var values: [String: [String: String]]
    private let file: URL
    private var pendingWrite: Task<Void, Never>?

    init(file: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("dlipa/version-titles-v1.json")) {
        self.file = file
        values = (try? Data(contentsOf: file)).flatMap {
            try? JSONDecoder().decode([String: [String: String]].self, from: $0)
        } ?? [:]
    }

    func titles(appID: String) -> [String: String] { values[appID] ?? [:] }

    func store(_ titles: [String: String], appID: String) {
        let valid = titles.filter { !$0.key.isEmpty && !$0.value.isEmpty }
        guard !valid.isEmpty else { return }
        values[appID, default: [:]].merge(valid) { _, fresh in fresh }
        pendingWrite?.cancel()
        pendingWrite = Task {
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
            flush()
        }
    }

    func flush() {
        // Bound disk use even after browsing many apps over a long installation.
        if values.count > 200 {
            for key in values.keys.sorted().prefix(values.count - 200) { values.removeValue(forKey: key) }
        }
        guard let data = try? JSONEncoder().encode(values) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
