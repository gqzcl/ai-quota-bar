import Foundation

public struct JWTClaims: Equatable, Sendable {
    public let email: String?
    public let expiration: Date?
    public let chatGPTAccountId: String?
    public let chatGPTPlanType: String?
    public let raw: [String: AnySendable]

    public init(
        email: String?,
        expiration: Date?,
        chatGPTAccountId: String?,
        chatGPTPlanType: String?,
        raw: [String: AnySendable] = [:]
    ) {
        self.email = email
        self.expiration = expiration
        self.chatGPTAccountId = chatGPTAccountId
        self.chatGPTPlanType = chatGPTPlanType
        self.raw = raw
    }
}

public enum AnySendable: Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case other
}

public enum JWTDecoder {
    public static func decode(_ jwt: String) -> JWTClaims? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }

        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")

        let remainder = payload.count % 4
        if remainder > 0 {
            payload += String(repeating: "=", count: 4 - remainder)
        }

        guard let data = Data(base64Encoded: payload),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        let email = json["email"] as? String
        var expiration: Date?
        if let expDouble = json["exp"] as? Double {
            expiration = Date(timeIntervalSince1970: expDouble)
        } else if let expInt = json["exp"] as? Int {
            expiration = Date(timeIntervalSince1970: Double(expInt))
        }

        let authClaim = json["https://api.openai.com/auth"] as? [String: Any]
        let accountId = authClaim?["chatgpt_account_id"] as? String
        let planType = authClaim?["chatgpt_plan_type"] as? String

        var flat: [String: AnySendable] = [:]
        for (k, v) in json {
            if let s = v as? String {
                flat[k] = .string(s)
            } else if let b = v as? Bool {
                flat[k] = .bool(b)
            } else if let d = v as? Double {
                flat[k] = .number(d)
            } else if v is NSNull {
                flat[k] = .null
            } else {
                flat[k] = .other
            }
        }

        return JWTClaims(
            email: email,
            expiration: expiration,
            chatGPTAccountId: accountId,
            chatGPTPlanType: planType,
            raw: flat
        )
    }
}
