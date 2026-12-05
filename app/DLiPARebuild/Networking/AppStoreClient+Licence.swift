import Foundation

extension AppStoreClient {
    /// Apple's purchase encoder adds hasBeenAuthedForBuy, the correlation key
    /// and client headers. A plain XMLPayload does not reproduce that request.
    func sendNativeBuy(appId: String, guid: String, account: Account, bag: StoreBag,
                       signer: SAPSigner, pricing: String) async throws -> LicenceRequestPlan.Reply {
        let host = (account.pod.isEmpty ? "" : "p" + account.pod + "-") + "buy.itunes.apple.com"
        var endpoint = try Self.trustedEndpoint(
            "https://" + host + "/WebObjects/MZFinance.woa/wa/buyProduct")
        var hops = 0
        while true {
            try Task.checkCancellation()
            let input = try LicenceRequestPlan.input(
                endpoint: endpoint, appID: appId, guid: guid, dsid: account.dsid,
                passwordToken: account.passwordToken, storefront: account.storefront,
                cookie: sessionCookieHeader, pricing: pricing, bag: bag.purchaseValues)
            AppLog.info("native buyProduct " + pricing + " for " + appId
                        + " via AMSPurchaseRequestEncoder", .download)
            let json = try await Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                return try signer.purchaseOnce(json: input)
            }.value
            let answer = try JSONDecoder().decode(LicenceRequestPlan.Answer.self, from: Data(json.utf8))
            guard let data = Data(base64Encoded: answer.bodyBase64) else {
                throw StoreError.failureType("purchase", "invalid native purchase response")
            }
            _ = captureCookieHeaderValues(answer.setCookie, host: URL(string: answer.url)?.host ?? "")
            AppLog.info("native buyProduct -> HTTP " + String(answer.status)
                        + ", " + String(data.count) + " bytes, "
                        + Self.responseDetail(from: data), .download)
            if (300..<400).contains(answer.status),
               let location = answer.header("Location"),
               let next = URL(string: location, relativeTo: endpoint)?.absoluteURL {
                hops += 1
                guard hops <= 3 else {
                    throw StoreError.httpError(answer.status, "too many purchase redirects")
                }
                // The bridge also restricts this to the buy host and selector.
                endpoint = try Self.trustedEndpoint(next.absoluteString)
                continue
            }
            return LicenceRequestPlan.Reply(status: answer.status, data: data)
        }
    }
}
