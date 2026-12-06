import Foundation

private struct TestFailure: Error, CustomStringConvertible { let description: String }

@MainActor
private final class ControlledLookup {
    var started: [String] = []
    var cancelled: Set<String> = []
    private var pending: [String: CheckedContinuation<String?, Never>] = [:]

    func resolve(_ identifier: String) async -> String? {
        started.append(identifier)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { pending[identifier] = $0 }
        } onCancel: {
            Task { @MainActor in self.cancelled.insert(identifier) }
        }
    }

    func finish(_ identifier: String, title: String? = nil) {
        pending.removeValue(forKey: identifier)?.resume(returning: title)
    }
}

@main
private struct VersionWorkflowTests {
    @MainActor
    static func main() async throws {
        try licenceEnvelope()
        try licenceConfirmation()
        try metadataIdentity()
        try cacheMigration()
        try persistentTitles()
        try await viewportScheduling()
        try await prefetchScheduling()
        try await cancellationAndDismissal()
        print("Swift workflow regression checks passed")
    }

    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw TestFailure(description: message) }
    }

    private static func licenceEnvelope() throws {
        let endpoint = URL(string: "https://p22-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/buyProduct")!
        let input = try LicenceRequestPlan.input(endpoint: endpoint, appID: "6738967378", guid: "AABBCCDDEEFF",
                                                 dsid: "123", passwordToken: "native", storefront: "143480-2,34",
                                                 cookie: "jar=fixture", pricing: "STDQ", bag: ["buyProduct": "fixture"])
        let json = try JSONSerialization.jsonObject(with: Data(input.utf8)) as! [String: Any]
        try expect(json["appID"] as? Int64 == 6_738_967_378, "app ID was truncated across the bridge")
        try expect(json["token"] as? String == "native", "native purchase credential was replaced")
        try expect(json["cookie"] as? String == "jar=fixture", "account cookie did not reach the native session")
        try expect(json["endpoint"] as? String == endpoint.absoluteString, "wrong purchase endpoint")
        try expect(json["body"] == nil && json["headers"] == nil, "Swift must not replace the native encoder")
        do {
            _ = try LicenceRequestPlan.input(endpoint: endpoint, appID: "invalid", guid: "AABBCCDDEEFF", dsid: "123",
                                              passwordToken: "native", storefront: "143480-2,34", cookie: "",
                                              pricing: "STDQ", bag: [:])
            throw TestFailure(description: "invalid product became app ID zero")
        } catch let error as NSError where error.domain == "LicenceRequestPlan" { }
        let answer = try JSONDecoder().decode(LicenceRequestPlan.Answer.self, from: Data(
            #"{"status":200,"url":"https://buy.itunes.apple.com","bodyBase64":"","headers":{"set-cookie":["one=1","two=2"],"LOCATION":["/next"]}}"#.utf8))
        try expect(answer.setCookie == ["one=1", "two=2"], "native cookies were joined and lost")
        try expect(answer.header("Location") == "/next", "native header lookup became case sensitive")
    }

    private static func metadataIdentity() throws {
        let latest: [[String: Any]] = [["metadata": ["softwareVersionExternalIdentifier": 200,
                                                      "bundleShortVersionString": "2.0"]]]
        try expect(VersionMetadata.title(in: latest, requestedID: "100") == nil, "latest version mislabeled a historical row")
        try expect(VersionMetadata.title(in: latest, requestedID: "200") == "2.0", "list response label was lost")
        let keyed: [String: Any] = ["100": ["metadata": ["bundleShortVersionString": "1.0"]]]
        try expect(VersionMetadata.title(in: keyed, requestedID: "100") == "1.0", "dictionary response did not resolve")
    }

    private static func licenceConfirmation() throws {
        func reply(_ status: Int, _ fields: [String: Any]) throws -> LicenceRequestPlan.Reply {
            LicenceRequestPlan.Reply(status: status, data: try PropertyListSerialization.data(
                fromPropertyList: fields, format: .xml, options: 0))
        }
        try expect(try reply(200, ["jingleDocType": "purchaseSuccess", "status": 0]).purchaseConfirmed, "valid purchase rejected")
        try expect(try !reply(500, [:]).purchaseConfirmed, "bare HTTP 500 falsely confirmed a licence")
        try expect(try !reply(200, ["jingleDocType": "purchaseSuccess"]).purchaseConfirmed, "absent status became success")
        try expect(try !reply(200, ["jingleDocType": "purchaseSuccess", "status": 0, "failureType": "2002"]).purchaseConfirmed, "credential refusal became success")
        try expect(!LicenceRequestPlan.Reply(status: 200, data: Data("Unable to process your request".utf8)).purchaseConfirmed, "non-plist became success")
    }

    private static func cacheMigration() throws {
        try expect(!KBSyncCachePolicy.requiresReset(storedRevision: nil, previousAppVersion: "1.4.1"), "1.0.0 adoption discarded a compatible cache")
        try expect(!KBSyncCachePolicy.requiresReset(storedRevision: 1, previousAppVersion: "1.0.1"), "marketing version reset invalidated cache")
        try expect(KBSyncCachePolicy.requiresReset(storedRevision: 0, previousAppVersion: "1.0.0"), "schema mismatch was ignored")
        try expect(KBSyncCachePolicy.requiresReset(storedRevision: nil, previousAppVersion: nil), "untracked cache was adopted")
        try expect(KBSyncCachePolicy.requiresReset(storedRevision: nil, previousAppVersion: "1.3.0"), "unknown old schema was adopted")
    }

    @MainActor
    private static func persistentTitles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("versions.json")
        let cache = VersionTitleCache(file: file)
        cache.store(["100": "1.0", "101": ""], appID: "app1")
        cache.store(["100": "8.0"], appID: "app2")
        cache.flush()
        let restored = VersionTitleCache(file: file)
        try expect(restored.titles(appID: "app1")["100"] == "1.0", "successful labels did not survive relaunch")
        try expect(restored.titles(appID: "app1")["101"] == nil, "empty result poisoned cache")
        try expect(restored.titles(appID: "app2")["100"] == "8.0", "app caches mixed")
    }

    @MainActor
    private static func eventually(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<1_000 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        throw TestFailure(description: message)
    }

    @MainActor
    private static func viewportScheduling() async throws {
        let lookup = ControlledLookup()
        let resolver = VersionResolver(delay: 0) { await lookup.resolve($0) }
        resolver.seed(["cached": "1.0"])
        resolver.updateVisible(["cached", "old1", "old2", "old3"])
        try await eventually("initial viewport did not start") { lookup.started.count == 2 }
        resolver.updateVisible(["new1", "new2"])
        try await eventually("offscreen requests were not cancelled") { lookup.cancelled == ["old1", "old2"] }
        try expect(lookup.started.count == 2, "cancelled encoders released slots before stopping")
        lookup.finish("old1", title: "stale")
        lookup.finish("old2", title: "stale")
        try await eventually("new viewport waited behind offscreen backlog") { lookup.started.count == 4 }
        try expect(Set(lookup.started.suffix(2)) == ["new1", "new2"], "new viewport did not take priority")
        try expect(!lookup.started.contains("old3") && !lookup.started.contains("cached"), "offscreen or cached row spent a slot")
        lookup.finish("new1", title: "3.1")
        lookup.finish("new2", title: "3.2")
        try await eventually("visible labels were not published") { resolver.titles["new2"] == "3.2" }
        try expect(resolver.titles["old1"] == nil, "cancelled result updated the list")
        resolver.stop()
    }

    @MainActor
    private static func cancellationAndDismissal() async throws {
        let lookup = ControlledLookup()
        let resolver = VersionResolver(workers: 1, delay: 0) { await lookup.resolve($0) }
        resolver.updateVisible(["one", "two"])
        try await eventually("first row did not start") { lookup.started == ["one"] }
        resolver.updateVisible(["one", "two", "three"])
        try expect(lookup.started == ["one"], "in-flight row started twice")
        resolver.stop()
        try await eventually("dismissal did not cancel") { lookup.cancelled.contains("one") }
        lookup.finish("one", title: "1.0")
        for _ in 0..<20 { await Task.yield() }
        try expect(lookup.started == ["one"] && resolver.titles.isEmpty, "dismissal left background work")
    }

    @MainActor
    private static func prefetchScheduling() async throws {
        let lookup = ControlledLookup()
        let resolver = VersionResolver(delay: 0) { await lookup.resolve($0) }
        resolver.updateVisible(["visible1", "visible2"], prefetch: ["ahead"])
        try await eventually("visible rows did not start before prefetch") { lookup.started.count == 2 }
        try expect(lookup.started == ["visible1", "visible2"], "prefetch outranked a visible row")
        lookup.finish("visible1", title: "1.0")
        try await eventually("prefetch did not use an idle slot") { lookup.started.contains("ahead") }
        try expect(lookup.started == ["visible1", "visible2", "ahead"], "prefetch order changed")
        resolver.stop()
    }
}
