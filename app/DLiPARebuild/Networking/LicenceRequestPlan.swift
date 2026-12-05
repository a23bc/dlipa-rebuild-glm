import Foundation

/// Credentials are tried on the purchase endpoint independently of the bag URL.
/// A frontend cookie is not interchangeable with the native passwordToken.
enum LicenceRequestPlan {
    struct Reply {
        let status: Int
        let failure: String
        let message: String
        let docType: String
        let jingleStatus: Int?

        init(status: Int, data: Data) {
            let plist = (try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil)) as? [String: Any] ?? [:]
            self.status = status
            failure = plist["failureType"] as? String ?? ""
            message = plist["customerMessage"] as? String ?? ""
            docType = plist["jingleDocType"] as? String ?? ""
            jingleStatus = plist["status"] as? Int
        }

        var purchaseConfirmed: Bool {
            status == 200 && failure.isEmpty && docType == "purchaseSuccess" && jingleStatus == 0
        }
    }

    struct Shape {
        let label: String
        let url: URL
        let token: String
        let cookie: String

        func request(appID: String, guid: String, dsid: String, storefront: String,
                     pricing: String, userAgent: String) throws -> URLRequest {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/x-apple-plist", forHTTPHeaderField: "Content-Type")
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue(dsid, forHTTPHeaderField: "iCloud-DSID")
            request.setValue(dsid, forHTTPHeaderField: "X-Dsid")
            request.setValue(storefront, forHTTPHeaderField: "X-Apple-Store-Front")
            request.setValue(token, forHTTPHeaderField: "X-Token")
            if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
            let payload: [String: Any] = [
                "appExtVrsId": "0",
                "hasAskedToFulfillPreorder": "true",
                "buyWithoutAuthorization": "true",
                "hasDoneAgeCheck": "true",
                "guid": guid,
                "needDiv": "0",
                "origPage": "Software-" + appID,
                "origPageLocation": "Buy",
                "price": "0",
                "pricingParameters": pricing,
                "productType": "C",
                "salableAdamId": Int64(appID) ?? 0,
            ]
            request.httpBody = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
            return request
        }
    }

    static func shapes(reference: URL, bag: URL, passwordToken: String, sessionToken: String,
                       frontendToken: String, cookie: String) -> [Shape] {
        // First reproduce upstream's request, including its cookie-free envelope.
        // Cookie-based fallbacks retain the credential that older sessions accepted.
        let candidates = [
            Shape(label: "reference/passwordToken", url: reference, token: passwordToken, cookie: ""),
            Shape(label: "reference/passwordToken+cookies", url: reference, token: passwordToken, cookie: cookie),
            Shape(label: "reference/mzAt0Fr", url: reference, token: frontendToken, cookie: cookie),
            Shape(label: "reference/sessionToken", url: reference, token: sessionToken, cookie: cookie),
            Shape(label: "bag/passwordToken", url: bag, token: passwordToken, cookie: cookie),
            Shape(label: "bag/mzAt0Fr", url: bag, token: frontendToken, cookie: cookie),
            Shape(label: "bag/sessionToken", url: bag, token: sessionToken, cookie: cookie),
        ]
        var seen: Set<String> = []
        return candidates.filter { shape in
            !shape.token.isEmpty && seen.insert(
                shape.url.absoluteString + "\u{0}" + shape.token + "\u{0}" + shape.cookie
            ).inserted
        }
    }
}
