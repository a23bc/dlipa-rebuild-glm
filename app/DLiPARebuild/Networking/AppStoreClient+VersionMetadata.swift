import Foundation

final class VersionRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension AppStoreClient {
    private struct PreparedVersionEnvelope: Decodable {
        struct Request: Decodable {
            let url: String
            let method: String
            let headers: [String: String]
            let bodyBase64: String
        }
        let preparedRequest: Request
    }

    /// The guest still builds the exact body and its Store proof. Only the
    /// network wait moves outside its lock, allowing cancellation and overlap.
    func versionString(appId: String, externalVersionId: String, guid: String,
                       account: Account, bag: StoreBag, signer: SAPSigner) async throws -> String? {
        try Task.checkCancellation()
        guard let endpoint = bag.volumeStoreDownloadProduct else {
            throw StoreError.noBagEndpoint
        }
        _ = try Self.trustedEndpoint(endpoint)
        var cookie = sessionCookieHeader
        if !cookie.contains("X-Token=") {
            let essentials = "X-Dsid=" + account.dsid + "; X-Token=" + account.sessionToken
            cookie = cookie.isEmpty ? essentials : cookie + "; " + essentials
        }
        let input: [String: Any] = [
            "dsid": account.dsid, "token": account.passwordToken,
            "storeFront": account.storefront, "endpoint": endpoint,
            "cookieHeader": cookie, "appID": Int64(appId) ?? 0,
            "externalVersionID": externalVersionId,
            "anisetteState": Keychain.anisetteState()?.base64EncodedString() ?? "",
        ]
        let data = try JSONSerialization.data(withJSONObject: input)
        let inputJSON = String(decoding: data, as: UTF8.self)
        let preparation = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try signer.prepareVersionRequest(json: inputJSON)
        }
        let json = try await withTaskCancellationHandler {
            try await preparation.value
        } onCancel: {
            preparation.cancel()
        }
        try Task.checkCancellation()
        let encoded = try JSONDecoder().decode(PreparedVersionEnvelope.self, from: Data(json.utf8)).preparedRequest
        guard encoded.method == "POST", let body = Data(base64Encoded: encoded.bodyBase64) else {
            throw StoreError.failureType("metadata", "invalid encoded version request")
        }
        var request = URLRequest(url: try Self.trustedEndpoint(encoded.url))
        request.httpMethod = encoded.method
        request.httpBody = body
        request.timeoutInterval = 30
        for (name, value) in encoded.headers { request.setValue(value, forHTTPHeaderField: name) }
        let started = Date()
        let (reply, response) = try await sendVersionRequest(request)
        guard response.statusCode == 200 else {
            throw StoreError.httpError(response.statusCode, "version metadata request failed")
        }
        let plist = try PropertyListSerialization.propertyList(from: reply, options: [], format: nil) as? [String: Any] ?? [:]
        let failure = plist["failureType"] as? String ?? ""
        guard failure.isEmpty || (failure == "5002" && plist["songList"] != nil) else {
            throw StoreError.failureType(failure, plist["customerMessage"] as? String ?? "")
        }
        let title = plist["songList"].flatMap { VersionMetadata.title(in: $0, requestedID: externalVersionId) }
        AppLog.info("version metadata " + externalVersionId + " in "
                    + String(format: "%.2f", Date().timeIntervalSince(started)) + "s", .download)
        return title
    }
}
