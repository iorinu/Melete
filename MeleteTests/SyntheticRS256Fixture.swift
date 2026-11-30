import Foundation
import Security

// テスト専用のRS256署名fixture。RSA 2048鍵をメモリ上だけに生成し（Keychain・diskには保存しない）、
// その公開鍵1件のJWKSと、Securityだけで署名したcompact JWTを作る。
// 署名の生成には検証側と同じライブラリ（JOSESwift）を使わない。値はすべて合成で、実際の認証には使わない
struct SyntheticRS256Fixture {
    enum FixtureError: Error {
        case keyGenerationFailed
        case publicKeyExportFailed
        case malformedDER
        case signingFailed
    }

    let keyID: String
    let jwks: Data
    private let privateKey: SecKey

    init(keyID: String = "synthetic-rs256-kid-0001") throws {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: 2048,
            kSecAttrIsPermanent: false,
            kSecPrivateKeyAttrs: [kSecAttrIsPermanent: false],
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            // エラー内容は出力せず、解放だけする
            _ = error?.takeRetainedValue()
            throw FixtureError.keyGenerationFailed
        }
        guard let publicKey = SecKeyCopyPublicKey(privateKey),
              let der = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            _ = error?.takeRetainedValue()
            throw FixtureError.publicKeyExportFailed
        }
        let (modulus, exponent) = try Self.parsePKCS1RSAPublicKey(der)
        let jwk: [String: Any] = ["kty": "RSA", "kid": keyID, "use": "sig", "alg": "RS256",
                                  "n": Self.base64URL(modulus), "e": Self.base64URL(exponent)]
        self.keyID = keyID
        self.jwks = try JSONSerialization.data(withJSONObject: ["keys": [jwk]], options: [.sortedKeys])
        self.privateKey = privateKey
    }

    // header.payload をRSASSA-PKCS1-v1_5 + SHA-256（=RS256）で署名したcompact JWTを返す
    func sign(claims: [String: Any]) throws -> String {
        let header: [String: Any] = ["alg": "RS256", "kid": keyID, "typ": "JWT"]
        let signingInput = try Self.segment(header) + "." + Self.segment(claims)
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256,
                                                    Data(signingInput.utf8) as CFData, &error) as Data? else {
            _ = error?.takeRetainedValue()
            throw FixtureError.signingFailed
        }
        return signingInput + "." + Self.base64URL(signature)
    }

    // OpenAIのissuerで、本物のverifierが合格とするclaims
    static func openAIClaims(nonce: String, audience: String, subject: String, now: Date) -> [String: Any] {
        let seconds = Int(now.timeIntervalSince1970)
        return ["iss": "https://auth.openai.com", "aud": audience, "nonce": nonce, "sub": subject,
                "iat": seconds - 60, "exp": seconds + 3600]
    }

    private static func segment(_ object: [String: Any]) throws -> String {
        base64URL(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // PKCS#1 RSAPublicKey（SEQUENCE { INTEGER n, INTEGER e }）のDERからn・eを取り出す。
    // INTEGERの先頭にある符号用の0x00は取り除く
    private static func parsePKCS1RSAPublicKey(_ der: Data) throws -> (Data, Data) {
        let bytes = [UInt8](der)
        var index = 0

        func readLength() throws -> Int {
            guard index < bytes.count else { throw FixtureError.malformedDER }
            let first = bytes[index]
            index += 1
            if first < 0x80 { return Int(first) }
            let count = Int(first & 0x7F)
            guard (1...4).contains(count), index + count <= bytes.count else { throw FixtureError.malformedDER }
            var length = 0
            for _ in 0..<count {
                length = (length << 8) | Int(bytes[index])
                index += 1
            }
            return length
        }

        func readInteger() throws -> Data {
            guard index < bytes.count, bytes[index] == 0x02 else { throw FixtureError.malformedDER }
            index += 1
            let length = try readLength()
            guard length > 0, index + length <= bytes.count else { throw FixtureError.malformedDER }
            var value = Array(bytes[index..<(index + length)])
            index += length
            while value.count > 1, value.first == 0x00 { value.removeFirst() }
            return Data(value)
        }

        guard bytes.first == 0x30 else { throw FixtureError.malformedDER }
        index = 1
        _ = try readLength()
        let modulus = try readInteger()
        let exponent = try readInteger()
        return (modulus, exponent)
    }
}
