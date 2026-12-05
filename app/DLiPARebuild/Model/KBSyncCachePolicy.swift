import Foundation

enum KBSyncCachePolicy {
    // Bump only when the guest/blob assumptions change, independently of the
    // public version and CI build number. Revision 1 adopts the 1.4.1 cache.
    static let revision = 1

    static func requiresReset(storedRevision: Int?, previousAppVersion: String?) -> Bool {
        if let storedRevision { return storedRevision != revision }
        return previousAppVersion != "1.4.1"
    }
}
