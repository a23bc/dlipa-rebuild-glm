import Combine
import Foundation

/// Only visible rows own work. A cancelled request keeps its slot until it has
/// actually stopped, so fast scrolling cannot accumulate background encoders.
@MainActor
final class VersionResolver: ObservableObject {
    @Published private(set) var titles: [String: String] = [:]
    private var visible: [String] = []
    private var running: [String: Task<Void, Never>] = [:]
    private var failed: Set<String> = []
    private var wakeup: Task<Void, Never>?
    private var active = true
    private let workers: Int
    private let delay: UInt64
    private let resolve: (String) async -> String?

    init(workers: Int = 2, delay: UInt64 = 100_000_000, resolve: @escaping (String) async -> String?) {
        self.workers = workers
        self.delay = delay
        self.resolve = resolve
    }

    func seed(_ cached: [String: String]) {
        titles.merge(cached.filter { !$0.value.isEmpty }) { current, _ in current }
    }

    func updateVisible(_ identifiers: [String]) {
        var seen: Set<String> = []
        let next = identifiers.filter { seen.insert($0).inserted }
        guard active, next != visible else { return }
        visible = next
        let wanted = Set(next)
        failed.formIntersection(wanted)
        for (identifier, task) in running where !wanted.contains(identifier) { task.cancel() }
        wakeup?.cancel()
        wakeup = Task {
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            pump()
        }
    }

    func removeVisible(_ identifier: String) {
        updateVisible(visible.filter { $0 != identifier })
    }

    func stop() {
        active = false
        visible = []
        wakeup?.cancel()
        for task in running.values { task.cancel() }
    }

    private func pump() {
        guard active else { return }
        for identifier in visible where running.count < workers {
            guard titles[identifier] == nil, running[identifier] == nil, !failed.contains(identifier) else { continue }
            running[identifier] = Task {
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
