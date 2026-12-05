import Foundation

/// Wire contract for native free-licence acquisition and strict confirmation.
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
            failure = plist["failureType"] as? String ?? (plist["failureType"] as? NSNumber)?.stringValue ?? ""
            message = plist["customerMessage"] as? String ?? ""
            docType = plist["jingleDocType"] as? String ?? ""
            jingleStatus = plist["status"] as? Int
        }

        var purchaseConfirmed: Bool {
            status == 200 && failure.isEmpty && docType == "purchaseSuccess" && jingleStatus == 0
        }
    }

    /// The bridge builds the purchase plist. This envelope only transports the
    /// native account and the current bag; it contains no hand-built HTTP body.
    static func input(endpoint: URL, appID: String, guid: String, dsid: String,
                      passwordToken: String, storefront: String, cookie: String,
                      pricing: String, bag: [String: Any]) throws -> String {
        guard let identifier = Int64(appID), identifier > 0 else {
            throw NSError(domain: "LicenceRequestPlan", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "invalid app identifier",
            ])
        }
        let input: [String: Any] = [
            "endpoint": endpoint.absoluteString, "appID": identifier, "guid": guid,
            "dsid": dsid, "token": passwordToken, "storefront": storefront,
            "cookie": cookie, "pricingParameters": pricing, "bag": bag,
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: input), as: UTF8.self)
    }

    struct Answer: Decodable {
        let status: Int
        let headers: [String: [String]]
        let bodyBase64: String
        let url: String

        func header(_ name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value.first
        }

        var setCookie: [String] {
            headers.filter { $0.key.caseInsensitiveCompare("Set-Cookie") == .orderedSame }.flatMap(\.value)
        }
    }
}
