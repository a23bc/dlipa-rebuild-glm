import Combine
import Foundation

/// Visible rows own priority. A cancelled request keeps its slot until it has
/// actually stopped, so fast scrolling cannot accumulate background encoders;
/// one nearby prefetch row may use an otherwise idle slot.
@MainActor
final class VersionResolver: ObservableObject {
    @Published private(set) var titles: [String: String] = [:]
    private var visible: [String] = []
    private var requested: [String] = []
    private var running: [String: Task<Void, Never>] = [:]
    private var failed: Set<String> = []
    private var wakeup: Task<Void, Never>?
    private var active = true
    private let workers: Int
    private let delay: UInt64
    private let resolve: (String) async -> String?

    init(workers: Int = 2, delay: UInt64 = 50_000_000, resolve: @escaping (String) async -> String?) {
        self.workers = workers
        self.delay = delay
        self.resolve = resolve
    }

    func seed(_ cached: [String: String]) {
        titles.merge(cached.filter { !$0.value.isEmpty }) { current, _ in current }
    }

    /// Visible rows are ordered first. The optional look-ahead rows only use an
    /// idle slot after all visible rows have been offered work.
    func updateVisible(_ identifiers: [String], prefetch: [String] = []) {
        var seen: Set<String> = []
        let nextVisible = identifiers.filter { seen.insert($0).inserted }
        let next = nextVisible + prefetch.filter { seen.insert($0).inserted }
        guard active, next != requested else { return }
        visible = nextVisible
        requested = next
        let wanted = Set(next)
        failed.formIntersection(wanted)
        for (identifier, task) in running where !wanted.contains(identifier) { task.cancel() }
        wakeup?.cancel()
        if running.isEmpty {
            pump()
        } else {
            wakeup = Task {
                do { try await Task.sleep(nanoseconds: delay) } catch { return }
                pump()
            }
        }
    }

    func removeVisible(_ identifier: String) {
        updateVisible(visible.filter { $0 != identifier })
    }

    func stop() {
        active = false
        visible = []
        requested = []
        wakeup?.cancel()
        for task in running.values { task.cancel() }
    }

    private func pump() {
        guard active else { return }
        for identifier in requested where running.count < workers {
            guard titles[identifier] == nil, running[identifier] == nil, !failed.contains(identifier) else { continue }
            running[identifier] = Task {
                if Task.isCancelled {
                    running.removeValue(forKey: identifier)
                    pump()
                    return
                }
                let title = await resolve(identifier)
                let cancelled = Task.isCancelled
                running.removeValue(forKey: identifier)
                if !cancelled, let title, !title.isEmpty {
                    titles[identifier] = title
                } else if !cancelled {
                    failed.insert(identifier)
                }
                pump()
            }
        }
    }
}
