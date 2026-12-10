import CommonCrypto
import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// The cryptography of encrypted backups (docs/BACKUP_ENCRYPTION_PLAN.md §5, §6, §8),
/// for Objective-C. Only combines CryptoKit (AES-GCM, HKDF, SHA-256), CommonCrypto
/// (PBKDF2) and the Secure Enclave; designs no primitive of its own.
///
/// Plain integrity hashes elsewhere in the app (backup content signatures, file
/// fingerprints) stay on CommonCrypto: they are not secrets, and their encoding
/// must not change.
@objc(WQMCrypto) public final class WQMCrypto: NSObject {

    @objc public static let errorDomain = "WQMCrypto"

    @objc(WQMCryptoError) public enum Failure: Int {
        case randomFailed = 1
        case badKey
        case authenticationFailed
        case truncated
        case malformed
        case readFailed
        case writeFailed
        case derivationFailed
        case enclaveUnavailable
        case enclaveFailed
    }

    static func error(_ code: Failure, _ detail: String = "", underlying: Error? = nil) -> NSError {
        var info: [String: Any] = [:]
        if !detail.isEmpty { info[NSDebugDescriptionErrorKey] = detail }
        if let underlying { info[NSUnderlyingErrorKey] = underlying }
        return NSError(domain: errorDomain, code: code.rawValue, userInfo: info)
    }

    // MARK: - Random and HKDF

    @objc public static func randomBytes(_ count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress, count > 0 else { return errSecSuccess }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        guard status == errSecSuccess else { throw error(.randomFailed, "SecRandomCopyBytes \(status)") }
        return data
    }

    /// HKDF-SHA256 (RFC 5869).
    @objc public static func hkdf(key: Data, salt: Data, info: Data, length: Int) -> Data {
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), salt: salt,
                                             info: info, outputByteCount: length)
        return derived.withUnsafeBytes { Data($0) }
    }

    // MARK: - AES-256-GCM, one message

    /// nonce (12) ‖ ciphertext ‖ tag (16). For wrapping keys and other small values.
    @objc public static func seal(_ plaintext: Data, key: Data, authenticating aad: Data) throws -> Data {
        guard key.count == 32 else { throw error(.badKey) }
        let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key), authenticating: aad)
        guard let combined = box.combined else { throw error(.malformed) }
        return combined
    }

    @objc public static func open(_ sealed: Data, key: Data, authenticating aad: Data) throws -> Data {
        guard key.count == 32 else { throw error(.badKey) }
        guard sealed.count >= 28 else { throw error(.truncated) }
        do {
            let box = try AES.GCM.SealedBox(combined: sealed)
            return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad)
        } catch {
            throw WQMCrypto.error(.authenticationFailed, underlying: error)
        }
    }

    // MARK: - AES-256-GCM STREAM, one file (§6.4)

    /// Plaintext bytes in each segment but the last.
    @objc public static let segmentSize = 1 << 20
    @objc public static let streamHeaderSize = 16
    static let tagSize = 16
    static let streamHeader: Data = {
        var header = Data("WQMB".utf8)
        header.append(0x01)
        header.append(Data(count: 11))
        return header
    }()

    /// Segment number (11 bytes, big-endian) ‖ last flag: a segment cut off, moved or
    /// dropped no longer opens.
    static func nonce(_ index: UInt64, last: Bool) throws -> AES.GCM.Nonce {
        var bytes = [UInt8](repeating: 0, count: 12)
        var value = index
        for position in stride(from: 10, through: 0, by: -1) {
            bytes[position] = UInt8(value & 0xff)
            value >>= 8
        }
        bytes[11] = last ? 1 : 0
        return try AES.GCM.Nonce(data: bytes)
    }

    /// Reads up to `count` bytes; fewer only at the end of the file.
    static func readFully(_ fd: Int32, _ count: Int) throws -> Data {
        var data = Data(count: count)
        var filled = 0
        try data.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            while filled < count {
                let got = read(fd, base + filled, count - filled)
                if got < 0 {
                    if errno == EINTR { continue }
                    throw error(.readFailed, String(cString: strerror(errno)))
                }
                if got == 0 { break }
                filled += got
            }
        }
        data.count = filled
        return data
    }

    static func writeFully(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { buffer in
            guard var base = buffer.baseAddress else { return }
            var left = buffer.count
            while left > 0 {
                let wrote = write(fd, base, left)
                if wrote < 0 {
                    if errno == EINTR { continue }
                    throw error(.writeFailed, String(cString: strerror(errno)))
                }
                base += wrote
                left -= wrote
            }
        }
    }

    /// Encrypts everything readable from `input` into `output`: the 16-byte header,
    /// then 1 MiB segments. Returns the plaintext length; `digest` gets its SHA-256.
    /// One segment in memory at a time.
    @objc(encryptStreamFrom:to:key:digest:progress:error:)
    public static func encryptStream(from input: Int32, to output: Int32, key: Data,
                                     digest: AutoreleasingUnsafeMutablePointer<NSData?>?,
                                     progress: ((Int64) -> Bool)?) throws -> NSNumber {
        guard key.count == 32 else { throw error(.badKey) }
        let symmetric = SymmetricKey(data: key)
        try writeFully(output, streamHeader)
        var hasher = SHA256()
        var index: UInt64 = 0
        var total: Int64 = 0
        var current = try readFully(input, segmentSize)
        while true {
            // A full segment may be the last one: look one segment ahead.
            let next = current.count == segmentSize ? try readFully(input, segmentSize) : Data()
            let last = next.isEmpty
            let box = try AES.GCM.seal(current, using: symmetric, nonce: try nonce(index, last: last),
                                       authenticating: index == 0 ? streamHeader : Data())
            try writeFully(output, box.ciphertext + box.tag)
            hasher.update(data: current)
            total += Int64(current.count)
            if let progress, !progress(Int64(current.count)) { throw error(.writeFailed, "cancelled") }
            if last {
                digest?.pointee = Data(hasher.finalize()) as NSData
                return NSNumber(value: total)
            }
            current = next
            index += 1
        }
    }

    /// Opens a stream written by encryptStream. Writes the plaintext to `output`, or
    /// only checks it when `output` is -1. Returns the plaintext length; `digest`
    /// gets its SHA-256. Fails on any changed, missing, extra or reordered byte.
    @objc(decryptStreamFrom:to:key:digest:progress:error:)
    public static func decryptStream(from input: Int32, to output: Int32, key: Data,
                                           digest: AutoreleasingUnsafeMutablePointer<NSData?>?,
                                           progress: ((Int64) -> Bool)?) throws -> NSNumber {
        guard key.count == 32 else { throw error(.badKey) }
        let symmetric = SymmetricKey(data: key)
        let header = try readFully(input, streamHeaderSize)
        guard header.count == streamHeaderSize else { throw error(.truncated, "header") }
        guard header == streamHeader else { throw error(.malformed, "header") }
        let sealedSize = segmentSize + tagSize
        var hasher = SHA256()
        var index: UInt64 = 0
        var total: Int64 = 0
        var current = try readFully(input, sealedSize)
        while true {
            guard current.count >= tagSize else { throw error(.truncated, "segment \(index)") }
            let next = current.count == sealedSize ? try readFully(input, sealedSize) : Data()
            let last = next.isEmpty
            let plaintext: Data
            do {
                let box = try AES.GCM.SealedBox(nonce: try nonce(index, last: last),
                                                ciphertext: current.prefix(current.count - tagSize),
                                                tag: current.suffix(tagSize))
                plaintext = try AES.GCM.open(box, using: symmetric,
                                             authenticating: index == 0 ? streamHeader : Data())
            } catch {
                throw WQMCrypto.error(.authenticationFailed, "segment \(index)", underlying: error)
            }
            hasher.update(data: plaintext)
            if output >= 0 { try writeFully(output, plaintext) }
            total += Int64(plaintext.count)
            if let progress, !progress(Int64(plaintext.count)) { throw error(.readFailed, "cancelled") }
            if last { break }
            current = next
            index += 1
        }
        digest?.pointee = Data(hasher.finalize()) as NSData
        return NSNumber(value: total)
    }

    /// encryptStream for bytes already in memory (summaries, file tables): the same
    /// format, so plaintext never has to touch the disk.
    @objc public static func sealStream(_ plaintext: Data, key: Data) throws -> Data {
        guard key.count == 32 else { throw error(.badKey) }
        let symmetric = SymmetricKey(data: key)
        var out = streamHeader
        var offset = 0
        var index: UInt64 = 0
        repeat {
            let end = min(offset + segmentSize, plaintext.count)
            let last = end == plaintext.count
            let box = try AES.GCM.seal(plaintext.subdata(in: offset..<end), using: symmetric,
                                       nonce: try nonce(index, last: last),
                                       authenticating: index == 0 ? streamHeader : Data())
            out.append(box.ciphertext)
            out.append(box.tag)
            offset = end
            index += 1
            if last { break }
        } while true
        return out
    }

    @objc public static func openStream(_ sealed: Data, key: Data) throws -> Data {
        guard key.count == 32 else { throw error(.badKey) }
        guard sealed.count >= streamHeaderSize + tagSize else { throw error(.truncated) }
        guard sealed.prefix(streamHeaderSize) == streamHeader else { throw error(.malformed, "header") }
        let symmetric = SymmetricKey(data: key)
        let sealedSize = segmentSize + tagSize
        var plaintext = Data()
        var offset = sealed.startIndex + streamHeaderSize
        var index: UInt64 = 0
        while true {
            let end = min(offset + sealedSize, sealed.endIndex)
            guard end - offset >= tagSize else { throw error(.truncated, "segment \(index)") }
            let last = end == sealed.endIndex
            let segment = sealed.subdata(in: offset..<end)
            do {
                let box = try AES.GCM.SealedBox(nonce: try nonce(index, last: last),
                                                ciphertext: segment.prefix(segment.count - tagSize),
                                                tag: segment.suffix(tagSize))
                plaintext.append(try AES.GCM.open(box, using: symmetric,
                                                  authenticating: index == 0 ? streamHeader : Data()))
            } catch {
                throw WQMCrypto.error(.authenticationFailed, "segment \(index)", underlying: error)
            }
            if last { return plaintext }
            offset = end
            index += 1
        }
    }

    // MARK: - PBKDF2 (§8.1)

    @objc public static let minimumIterations: UInt32 = 600_000
    @objc public static let maximumIterations: UInt32 = 20_000_000

    @objc public static func pbkdf2(password: Data, salt: Data, iterations: UInt32, length: Int) throws -> Data {
        guard iterations >= minimumIterations, iterations <= maximumIterations, salt.count == 16 else {
            throw error(.derivationFailed, "parameters")
        }
        var derived = Data(count: length)
        let status = derived.withUnsafeMutableBytes { out in
            password.withUnsafeBytes { pass in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                         pass.bindMemory(to: CChar.self).baseAddress, password.count,
                                         saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations,
                                         out.bindMemory(to: UInt8.self).baseAddress, length)
                }
            }
        }
        guard status == kCCSuccess else { throw error(.derivationFailed, "status \(status)") }
        return derived
    }

    /// Iterations taking about `milliseconds` on this device, never fewer than 600,000.
    @objc public static func calibratedIterations(milliseconds: UInt32) -> UInt32 {
        let measured = CCCalibratePBKDF(CCPBKDFAlgorithm(kCCPBKDF2), 16, 16,
                                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 32, milliseconds)
        return min(max(measured, minimumIterations), maximumIterations)
    }

    // MARK: - Secure Enclave (§5.3, §5.4)

    @objc public static var secureEnclaveAvailable: Bool { SecureEnclave.isAvailable }

    static let enclaveAlgorithm = SecKeyAlgorithm.eciesEncryptionCofactorVariableIVX963SHA256AESGCM

    /// A new P-256 key that never leaves the Secure Enclave, kept in the keychain under
    /// `tag`. With `userPresence`, every use asks for Face ID, Touch ID or the passcode.
    @objc public static func createEnclaveKey(tag: Data, userPresence: Bool, accessGroup: String?) throws -> SecKey {
        guard SecureEnclave.isAvailable else { throw error(.enclaveUnavailable) }
        var flags: SecAccessControlCreateFlags = [.privateKeyUsage]
        if userPresence { flags.insert(.userPresence) }
        var cfError: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(kCFAllocatorDefault,
                                                           kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           flags, &cfError) else {
            throw error(.enclaveFailed, "access control", underlying: cfError?.takeRetainedValue())
        }
        var privateAttributes: [String: Any] = [kSecAttrIsPermanent as String: true,
                                                kSecAttrApplicationTag as String: tag,
                                                kSecAttrAccessControl as String: access]
        if let accessGroup { privateAttributes[kSecAttrAccessGroup as String] = accessGroup }
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                                         kSecAttrKeySizeInBits as String: 256,
                                         kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
                                         kSecPrivateKeyAttrs as String: privateAttributes]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &cfError) else {
            throw error(.enclaveFailed, "create", underlying: cfError?.takeRetainedValue())
        }
        return key
    }

    /// The key stored under `tag`, or nil. `context`: an LAContext the user already
    /// passed, so using a key with userPresence does not ask again (§5.4).
    @objc public static func enclaveKey(tag: Data, context: LAContext?) -> SecKey? {
        return enclaveKey(tag: tag, context: context, status: nil)
    }

    /// As enclaveKey(tag:context:); `status` says why nothing came back: errSecItemNotFound
    /// when there is no such key, anything else when the keychain could not be asked now
    /// (a locked phone). A key that could not be looked up is not a key that is gone.
    @objc public static func enclaveKey(tag: Data, context: LAContext?, status: UnsafeMutablePointer<OSStatus>?) -> SecKey? {
        var query: [String: Any] = [kSecClass as String: kSecClassKey,
                                    kSecAttrApplicationTag as String: tag,
                                    kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
                                    kSecReturnRef as String: true]
        if let context { query[kSecUseAuthenticationContext as String] = context }
        var result: CFTypeRef?
        let found = SecItemCopyMatching(query as CFDictionary, &result)
        status?.pointee = found
        guard found == errSecSuccess, let key = result, CFGetTypeID(key) == SecKeyGetTypeID() else { return nil }
        return (key as! SecKey)
    }

    @objc public static func deleteEnclaveKey(tag: Data) {
        let query: [String: Any] = [kSecClass as String: kSecClassKey,
                                    kSecAttrApplicationTag as String: tag,
                                    kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave]
        SecItemDelete(query as CFDictionary)
    }

    /// ECIES to the public half of an enclave key: anyone may encrypt, only this
    /// device's Secure Enclave can decrypt.
    @objc public static func enclaveEncrypt(_ plaintext: Data, key: SecKey) throws -> Data {
        guard let publicKey = SecKeyCopyPublicKey(key) else { throw error(.enclaveFailed, "public key") }
        var cfError: Unmanaged<CFError>?
        guard let sealed = SecKeyCreateEncryptedData(publicKey, enclaveAlgorithm, plaintext as CFData, &cfError) else {
            throw error(.enclaveFailed, "encrypt", underlying: cfError?.takeRetainedValue())
        }
        return sealed as Data
    }

    @objc public static func enclaveDecrypt(_ sealed: Data, key: SecKey) throws -> Data {
        var cfError: Unmanaged<CFError>?
        guard let plaintext = SecKeyCreateDecryptedData(key, enclaveAlgorithm, sealed as CFData, &cfError) else {
            throw error(.enclaveFailed, "decrypt", underlying: cfError?.takeRetainedValue())
        }
        return plaintext as Data
    }
}
