import Foundation

enum VersionMetadata {
    static func titles(in songList: Any) -> [String: String] {
        var result: [String: String] = [:]
        if let rows = songList as? [[String: Any]] {
            for row in rows { append(row, fallbackID: nil, to: &result) }
        } else if let rows = songList as? [String: Any] {
            for (identifier, row) in rows {
                if let row = row as? [String: Any] { append(row, fallbackID: identifier, to: &result) }
            }
        }
        return result
    }

    static func title(in songList: Any, requestedID: String) -> String? {
        if let title = titles(in: songList)[requestedID] { return title }
        // Some replies omit the ID altogether. An explicit, different ID must
        // never label the requested historical build with the latest version.
        guard let row = (songList as? [[String: Any]])?.first else { return nil }
        let source = row["metadata"] as? [String: Any] ?? row
        guard identifier(in: source) == nil else { return nil }
        return source["bundleShortVersionString"] as? String
    }

    private static func append(_ row: [String: Any], fallbackID: String?, to result: inout [String: String]) {
        let source = row["metadata"] as? [String: Any] ?? row
        guard let identifier = identifier(in: source) ?? fallbackID,
              let title = source["bundleShortVersionString"] as? String, !title.isEmpty else { return }
        result[identifier] = title
    }

    private static func identifier(in source: [String: Any]) -> String? {
        (source["softwareVersionExternalIdentifier"] ?? source["externalVersionIdentifier"])
            .map { String(describing: $0) }
    }
}
