import CryptoKit
import Foundation
import Security

/// Verify the signed ZIP before parsing it. As in Chromium's
/// components/crx_file/crx_verifier.cc, require BOTH the extension's proof
/// and the production Chrome Web Store proof, not just a matching manifest key.
struct CRX3 {
    let key: Data
    let zip: Data

    private static let publisher = "61f7f2a6bfcf74cd0bc1fe2497cc9b04254c658f79f2145392867ea8366367cf"
    private static var invalid: WorkspaceError { WorkspaceError("Invalid or unverified Chrome Web Store package.") }

    init(_ data: Data, expectedID: String) throws {
        guard data.count >= 12, data.starts(with: [67, 114, 50, 52, 3, 0, 0, 0]) else { throw Self.invalid }
        let length = data[8..<12].reversed().reduce(0) { $0 * 256 + Int($1) }
        guard length <= 1024 * 1024, 12 + length < data.count else { throw Self.invalid }
        let header = try Fields(data.subdata(in: 12..<(12 + length)))
        let signed = try header.one(10000)
        let id = try Fields(signed).one(1)
        guard id.count == 16 else { throw Self.invalid }
        let archive = data.subdata(in: (12 + length)..<data.count)
        var hash = SHA256()
        hash.update(data: Data("CRX3 SignedData\0".utf8))
        var count = UInt32(signed.count).littleEndian
        withUnsafeBytes(of: &count) { hash.update(bufferPointer: $0) }
        hash.update(data: signed)
        hash.update(data: archive)
        let digest = hash.finalize()

        var developerKey: Data?
        var fromStore = false
        for type in [2, 3] {
            for proof in header.values[type] ?? [] {
                let fields = try Fields(proof)
                let publicKey = try fields.one(1)
                let signature = try fields.one(2)
                let fingerprint = SHA256.hash(data: publicKey)
                if type == 2 {
                    let attributes = [kSecAttrKeyClass: kSecAttrKeyClassPublic, kSecAttrKeyType: kSecAttrKeyTypeRSA]
                    guard let rsa = SecKeyCreateWithData(publicKey as CFData, attributes as CFDictionary, nil),
                          SecKeyVerifySignature(rsa, .rsaSignatureDigestPKCS1v15SHA256, Data(digest) as CFData,
                                                signature as CFData, nil) else { throw Self.invalid }
                } else {
                    let ec = try P256.Signing.PublicKey(derRepresentation: publicKey)
                    let proof = try P256.Signing.ECDSASignature(derRepresentation: signature)
                    guard ec.isValidSignature(proof, for: digest) else { throw Self.invalid }
                    if fingerprint.map({ String(format: "%02x", $0) }).joined() == Self.publisher { fromStore = true }
                }
                if fingerprint.prefix(16).elementsEqual(id) { developerKey = publicKey }
            }
        }
        guard fromStore, let developerKey, ExtensionDiscovery.identifier(for: developerKey) == expectedID else {
            throw Self.invalid
        }
        key = developerKey
        zip = archive
    }

    /// The CRX3 header, proofs and signed ID use only length-delimited protobuf
    /// fields. Reject unsupported encodings, oversized lengths and ambiguous singletons.
    private struct Fields {
        var values: [Int: [Data]] = [:]

        init(_ bytes: Data) throws {
            var index = 0
            func number() throws -> Int {
                var value = 0
                for shift in stride(from: 0, through: 28, by: 7) {
                    guard index < bytes.count else { throw invalid }
                    let byte = bytes[index]
                    index += 1
                    value |= Int(byte & 0x7f) << shift
                    if byte < 128 { return value }
                }
                throw invalid
            }
            var fields = 0
            while index < bytes.count {
                let tag = try number()
                let length = try number()
                fields += 1
                guard fields <= 32, tag >> 3 > 0, tag & 7 == 2, length <= bytes.count - index else { throw invalid }
                values[tag >> 3, default: []].append(bytes.subdata(in: index..<(index + length)))
                index += length
            }
        }

        func one(_ tag: Int) throws -> Data {
            guard let field = values[tag], field.count == 1 else { throw invalid }
            return field[0]
        }
    }
}
