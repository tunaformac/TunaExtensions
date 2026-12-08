import CryptoKit
import Foundation

struct EntryTOTP {
    private enum Algorithm: String {
        case sha1 = "SHA1"
        case sha256 = "SHA256"
        case sha512 = "SHA512"
    }

    private let key: SymmetricKey
    private let algorithm: Algorithm
    private let period: UInt64
    private let digits: Int

    init?(uri: String) {
        guard let components = URLComponents(string: uri, encodingInvalidCharacters: false),
              components.scheme?.lowercased() == "otpauth", components.host?.lowercased() == "totp",
              components.path.count > 1, components.user == nil, components.password == nil,
              components.port == nil, components.fragment == nil else { return nil }
        var parameters: [String: String] = [:]
        let supportedParameters = ["secret", "algorithm", "digits", "period"]
        for item in components.queryItems ?? [] where supportedParameters.contains(item.name) {
            guard let value = item.value, parameters.updateValue(value, forKey: item.name) == nil else { return nil }
        }
        guard let secret = parameters["secret"], let bytes = Self.base32Decoded(secret),
              let algorithm = Algorithm(rawValue: (parameters["algorithm"] ?? "SHA1").uppercased()),
              let period = UInt64(parameters["period"] ?? "30"), period > 0,
              let digits = Int(parameters["digits"] ?? "6"), digits == 6 || digits == 8 else { return nil }

        key = SymmetricKey(data: bytes)
        self.algorithm = algorithm
        self.period = period
        self.digits = digits
    }

    func code(at time: Date) -> String? {
        guard let seconds = UInt64(exactly: time.timeIntervalSince1970.rounded(.down)) else { return nil }
        var counter = (seconds / period).bigEndian
        let message = withUnsafeBytes(of: &counter) { Data($0) }
        let digest: [UInt8]
        switch algorithm {
        case .sha1: digest = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256: digest = Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512: digest = Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }

        let offset = Int(digest[digest.count - 1] & 15)
        let number = digest[offset..<(offset + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } & 0x7fff_ffff
        let code = String(number % (digits == 6 ? 1_000_000 : 100_000_000))
        return String(repeating: "0", count: digits - code.count) + code
    }

    private static func base32Decoded(_ value: String) -> Data? {
        let symbols = value.utf8.prefix { $0 != 61 }
        let padding = value.utf8.count - symbols.count
        guard [0, 2, 4, 5, 7].contains(symbols.count % 8),
              padding == 0 || (padding < 8 && value.utf8.count.isMultiple(of: 8)
                               && value.utf8.dropFirst(symbols.count).allSatisfy({ $0 == 61 })) else { return nil }

        var buffer: UInt16 = 0
        var bits = 0
        var decoded = Data()
        for symbol in symbols {
            let digit: UInt8
            switch symbol {
            case 65...90: digit = symbol - 65
            case 97...122: digit = symbol - 97
            case 50...55: digit = symbol - 50 + 26
            default: return nil
            }
            buffer = (buffer << 5) | UInt16(digit)
            bits += 5
            if bits >= 8 {
                bits -= 8
                decoded.append(UInt8(buffer >> bits))
                buffer &= (1 << bits) - 1
            }
        }
        guard buffer == 0, !decoded.isEmpty else { return nil }
        return decoded
    }
}
