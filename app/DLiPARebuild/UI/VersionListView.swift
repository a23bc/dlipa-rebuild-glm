import SwiftUI

@MainActor
struct VersionListView: View {
    let app: StoreApp
    var onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLocalization) private var localization
    @StateObject private var resolver: VersionResolver
    @State private var versions: AppStoreClient.VersionList?
    @State private var errorText: String?
    @State private var loading = true

    init(app: StoreApp, onPick: @escaping (String) -> Void) {
        self.app = app
        self.onPick = onPick
        _resolver = StateObject(wrappedValue: VersionResolver { identifier in
            await AppSession.shared.versionString(for: app, versionID: identifier)
        })
    }

    var body: some View {
        NavigationView {
            Group {
                if loading {
                    ProgressView(localization.text("hud_loading"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorText {
                    EmptyStateView(title: localization.text("common_failed"), systemImage: "exclamationmark.triangle",
                                   detail: errorText)
                } else if let versions {
                    history(versions)
                }
            }
            .navigationTitle(localization.text("alert_version_history"))
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localization.text("common_done")) { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .task { await load() }
        .onDisappear { resolver.stop() }
    }

    private func history(_ list: AppStoreClient.VersionList) -> some View {
        GeometryReader { viewport in
            List {
                ForEach(ordered(list), id: \.self) { identifier in
                    Button {
                        onPick(identifier)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(resolver.titles[identifier] ?? " ")
                                    .foregroundColor(.primary)
                                Text(identifier)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .background(GeometryReader { row in
                        Color.clear.preference(key: VersionRowFrames.self,
                                               value: [identifier: row.frame(in: .named("versionViewport"))])
                    })
                }
            }
            .coordinateSpace(name: "versionViewport")
            .onPreferenceChange(VersionRowFrames.self) { frames in
                // List preloads cells outside the screen. Geometry, rather than
                // onAppear, decides which rows should spend a request slot.
                let bounds = CGRect(origin: .zero, size: viewport.size)
                let ordered = frames.filter { $0.value.height > 0 }
                    .sorted { $0.value.minY < $1.value.minY }
                let visible = ordered.filter { $0.value.intersects(bounds) }.map(\.key)
                let visibleIDs = Set(visible)
                let prefetch: [String]
                if visible.isEmpty {
                    prefetch = []
                } else {
                    let candidates = ordered.filter { row in
                        !visibleIDs.contains(row.key)
                            && (row.value.minY >= bounds.maxY || row.value.maxY <= bounds.minY)
                    }
                    prefetch = candidates.min { left, right in
                        distanceToViewport(left.value, bounds: bounds)
                            < distanceToViewport(right.value, bounds: bounds)
                    }.map { [$0.key] } ?? []
                }
                resolver.updateVisible(visible, prefetch: prefetch)
            }
        }
    }

    private func distanceToViewport(_ frame: CGRect, bounds: CGRect) -> CGFloat {
        if frame.maxY < bounds.minY { return bounds.minY - frame.maxY }
        if frame.minY > bounds.maxY { return frame.minY - bounds.maxY }
        return 0
    }

    private func ordered(_ list: AppStoreClient.VersionList) -> [String] {
        Set(list.identifiers).sorted { left, right in
            if left == right { return false }
            if left == list.latest { return true }
            if right == list.latest { return false }
            return (Int64(left) ?? 0) > (Int64(right) ?? 0)
        }
    }

    private func load() async {
        loading = true
        errorText = nil
        resolver.seed(AppSession.shared.cachedVersionTitles(for: app))
        defer { loading = false }
        do {
            versions = try await AppSession.shared.versions(for: app)
            try Task.checkCancellation()
            resolver.seed(AppSession.shared.cachedVersionTitles(for: app))
        } catch {
            guard !Task.isCancelled else { return }
            errorText = error.localizedDescription
            AppLog.error("version lookup failed: " + error.localizedDescription, .download)
        }
    }
}

private struct VersionRowFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, latest in latest }
    }
}
