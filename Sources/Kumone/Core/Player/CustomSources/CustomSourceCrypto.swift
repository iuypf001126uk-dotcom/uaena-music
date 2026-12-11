import CommonCrypto
import CryptoKit
import Foundation
import Security

/// The native half of `lx.utils`: the primitives LX Music hands custom
/// sources through Node's `crypto`, `Buffer` and `zlib`.
enum CustomSourceCrypto {
    enum Failure: LocalizedError {
        case unsupportedCipher(String)
        case invalidKeyLength
        case cipherFailed(Int32)
        case invalidPublicKey
        case rsaFailed(String)
        case zlib(String)

        var errorDescription: String? {
            switch self {
            case .unsupportedCipher(let mode): return "Unsupported cipher: \(mode)"
            case .invalidKeyLength: return "Invalid key length"
            case .cipherFailed(let status): return "Cipher failed (\(status))"
            case .invalidPublicKey: return "Invalid RSA public key"
            case .rsaFailed(let reason): return "RSA encryption failed: \(reason)"
            case .zlib(let reason): return reason
            }
        }
    }

    static func md5Hex(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func randomBytes(_ count: Int) -> Data {
        guard count > 0 else { return Data() }
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        if status != errSecSuccess {
            for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max) }
        }
        return bytes
    }

    /// Node's `createCipheriv(mode, key, iv)` — what LX Music's
    /// `lx.utils.crypto.aesEncrypt` is (desktop preload.js) — with
    /// default PKCS#7 padding for block modes. Supports
    /// `aes-{128,192,256}-{cbc,ecb,cfb,cfb8,ofb,ctr}` (hyphens optional).
    ///
    /// Key/IV are resolved leniently where scripts in the wild deviate
    /// from Node's strict lengths and would otherwise die with a wrapped
    /// "aesEncrypt failed": a valid AES key size (16/24/32) is used as
    /// given even if it disagrees with the mode's bit count, a hex-string
    /// key/IV of exactly twice the needed length is hex-decoded, an
    /// over-long IV is truncated, a short/empty IV zero-padded (ECB
    /// ignores the IV, as Node allows null there).
    static func aesEncrypt(_ data: Data, mode: String, key: Data, iv: Data) throws -> Data {
        let compact = mode.lowercased().filter { $0 != "-" && $0 != "_" }
        guard compact.hasPrefix("aes") else { throw Failure.unsupportedCipher(mode) }
        let rest = compact.dropFirst(3)
        let bitsText = rest.prefix(while: \.isNumber)
        guard let bits = Int(bitsText), [128, 192, 256].contains(bits) else {
            throw Failure.unsupportedCipher(mode)
        }
        let modeName = String(rest.dropFirst(bitsText.count))
        let ccMode: CCMode
        let padded: Bool
        switch modeName {
        case "ecb": ccMode = CCMode(kCCModeECB); padded = true
        case "cbc": ccMode = CCMode(kCCModeCBC); padded = true
        case "cfb": ccMode = CCMode(kCCModeCFB); padded = false
        case "cfb8": ccMode = CCMode(kCCModeCFB8); padded = false
        case "ofb": ccMode = CCMode(kCCModeOFB); padded = false
        case "ctr": ccMode = CCMode(kCCModeCTR); padded = false
        default: throw Failure.unsupportedCipher(mode)
        }
        let keyBytes = try resolvedKey(key, bits: bits)
        var ivBytes = [UInt8](iv)
        if modeName != "ecb" {
            if ivBytes.count == kCCBlockSizeAES128 * 2, let decoded = hexDecoded(iv) {
                ivBytes = decoded
            }
            if ivBytes.count > kCCBlockSizeAES128 { ivBytes = Array(ivBytes.prefix(kCCBlockSizeAES128)) }
            while ivBytes.count < kCCBlockSizeAES128 { ivBytes.append(0) }
        }

        var cryptor: CCCryptorRef?
        let createStatus = keyBytes.withUnsafeBufferPointer { keyPtr in
            ivBytes.withUnsafeBufferPointer { ivPtr in
                CCCryptorCreateWithMode(
                    CCOperation(kCCEncrypt), ccMode, CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(padded ? ccPKCS7Padding : ccNoPadding),
                    modeName == "ecb" ? nil : ivPtr.baseAddress,
                    keyPtr.baseAddress, keyBytes.count,
                    nil, 0, 0,
                    // Node's aes-*-ctr counts big-endian.
                    CCModeOptions(modeName == "ctr" ? kCCModeOptionCTR_BE : 0),
                    &cryptor
                )
            }
        }
        guard createStatus == kCCSuccess, let cryptor else { throw Failure.cipherFailed(createStatus) }
        defer { CCCryptorRelease(cryptor) }

        let input = [UInt8](data)
        var output = [UInt8](repeating: 0, count: input.count + kCCBlockSizeAES128)
        var moved = 0
        var finalMoved = 0
        let updateStatus = input.withUnsafeBufferPointer { inPtr in
            output.withUnsafeMutableBufferPointer { outPtr in
                // A dummy address for empty input: CCCryptorUpdate wants a
                // non-nil pointer even at length 0, and empty plaintext
                // must still yield the PKCS#7 padding block.
                let inputAddress: UnsafeRawPointer? = inPtr.baseAddress.map(UnsafeRawPointer.init)
                    ?? outPtr.baseAddress.map(UnsafeRawPointer.init)
                return CCCryptorUpdate(cryptor, inputAddress, input.count,
                                       outPtr.baseAddress, outPtr.count, &moved)
            }
        }
        guard updateStatus == kCCSuccess else { throw Failure.cipherFailed(updateStatus) }
        let finalStatus = output.withUnsafeMutableBufferPointer { outPtr in
            CCCryptorFinal(cryptor, outPtr.baseAddress?.advanced(by: moved),
                           outPtr.count - moved, &finalMoved)
        }
        guard finalStatus == kCCSuccess else { throw Failure.cipherFailed(finalStatus) }
        return Data(output.prefix(moved + finalMoved))
    }

    private static func resolvedKey(_ key: Data, bits: Int) throws -> [UInt8] {
        if key.count == bits / 8 { return [UInt8](key) }
        if key.count == bits / 4, let decoded = hexDecoded(key), decoded.count == bits / 8 {
            return decoded
        }
        if [16, 24, 32].contains(key.count) { return [UInt8](key) }
        throw Failure.invalidKeyLength
    }

    /// The bytes of an all-hex ASCII string, or nil if it is not one.
    private static func hexDecoded(_ data: Data) -> [UInt8]? {
        guard data.count % 2 == 0,
              let string = String(data: data, encoding: .ascii),
              string.allSatisfy(\.isHexDigit)
        else { return nil }
        var bytes: [UInt8] = []
        var index = string.startIndex
        while index < string.endIndex {
            let next = string.index(index, offsetBy: 2)
            guard let byte = UInt8(string[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes
    }

    /// LX desktop's `rsaEncrypt`: the input left-padded with zeros to the
    /// key size and encrypted without padding (`RSA_NO_PADDING`).
    static func rsaEncryptNoPadding(_ data: Data, publicKeyPEM: String) throws -> Data {
        let body = publicKeyPEM
            .components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") }
            .joined()
            .filter { !$0.isWhitespace }
        guard let der = Data(base64Encoded: body) else { throw Failure.invalidPublicKey }
        let pkcs1 = DER.pkcs1RSAPublicKey(fromSPKI: der) ?? der
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attributes as CFDictionary, &error) else {
            throw Failure.invalidPublicKey
        }
        let blockSize = SecKeyGetBlockSize(key)
        guard data.count <= blockSize else { throw Failure.rsaFailed("data too long") }
        let padded = Data(count: blockSize - data.count) + data
        guard let encrypted = SecKeyCreateEncryptedData(key, .rsaEncryptionRaw, padded as CFData, &error) else {
            let reason = (error?.takeRetainedValue()).map { CFErrorCopyDescription($0) as String } ?? "unknown"
            throw Failure.rsaFailed(reason)
        }
        return encrypted as Data
    }

    /// Node's lenient base64: standard or URL-safe alphabet, padding
    /// optional, anything else skipped.
    static func base64Decode(_ string: String) -> Data {
        var cleaned = String(string.unicodeScalars.compactMap { scalar -> Character? in
            switch scalar {
            case "-": return "+"
            case "_": return "/"
            case "A"..."Z", "a"..."z", "0"..."9", "+", "/": return Character(scalar)
            default: return nil
            }
        })
        let remainder = cleaned.count % 4
        if remainder == 1 { cleaned.removeLast() }
        else if remainder > 1 { cleaned += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: cleaned) ?? Data()
    }

    /// Node's `zlib.inflate`: a zlib stream (RFC 1950).
    static func inflate(_ data: Data) throws -> Data {
        guard data.count >= 6, data[data.startIndex] & 0x0F == 8,
              (UInt16(data[data.startIndex]) << 8 | UInt16(data[data.startIndex + 1])) % 31 == 0
        else { throw Failure.zlib("incorrect header check") }
        let deflated = data.dropFirst(2).dropLast(4)
        do {
            return try (Data(deflated) as NSData).decompressed(using: .zlib) as Data
        } catch {
            throw Failure.zlib("invalid stored block lengths")
        }
    }

    /// Node's `zlib.deflate`: a zlib stream (RFC 1950).
    static func deflate(_ data: Data) throws -> Data {
        let deflated: Data
        do {
            deflated = try (data as NSData).compressed(using: .zlib) as Data
        } catch {
            throw Failure.zlib("deflate failed")
        }
        var output = Data([0x78, 0x9C])
        output.append(deflated)
        let checksum = adler32(data)
        output.append(contentsOf: [
            UInt8(checksum >> 24 & 0xFF), UInt8(checksum >> 16 & 0xFF),
            UInt8(checksum >> 8 & 0xFF), UInt8(checksum & 0xFF),
        ])
        return output
    }

    static func adler32(_ data: Data) -> UInt32 {
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65_521
            b = (b + a) % 65_521
        }
        return b << 16 | a
    }

    /// Just enough DER to unwrap an X.509 SubjectPublicKeyInfo into the
    /// PKCS#1 RSAPublicKey that `SecKeyCreateWithData` takes.
    enum DER {
        static func pkcs1RSAPublicKey(fromSPKI der: Data) -> Data? {
            let bytes = [UInt8](der)
            var index = 0
            // SubjectPublicKeyInfo ::= SEQUENCE { algorithm SEQUENCE, subjectPublicKey BIT STRING }
            guard readTag(0x30, bytes, &index) != nil else { return nil }
            guard let algorithmLength = readTag(0x30, bytes, &index) else { return nil }
            index += algorithmLength
            guard let bitStringLength = readTag(0x03, bytes, &index), bitStringLength > 1,
                  index + bitStringLength <= bytes.count
            else { return nil }
            // Skip the unused-bits byte.
            return Data(bytes[(index + 1)..<(index + bitStringLength)])
        }

        private static func readTag(_ tag: UInt8, _ bytes: [UInt8], _ index: inout Int) -> Int? {
            guard index < bytes.count, bytes[index] == tag else { return nil }
            index += 1
            guard index < bytes.count else { return nil }
            var length = Int(bytes[index])
            index += 1
            if length & 0x80 != 0 {
                let count = length & 0x7F
                guard count > 0, count <= 4, index + count <= bytes.count else { return nil }
                length = 0
                for _ in 0..<count {
                    length = length << 8 | Int(bytes[index])
                    index += 1
                }
            }
            return length
        }
    }
}
