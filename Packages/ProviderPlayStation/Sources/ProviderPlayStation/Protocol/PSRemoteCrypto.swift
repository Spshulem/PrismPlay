import CommonCrypto
import CryptoKit
import Foundation
import Synchronization

// MARK: - Constant Tables & AES-128-ECB

/// Embedded constant tables for the PS5 Remote Play protocol (`lucasdcampos/ignite` MIT specification).
public struct PSRpCryptTables: Sendable {
    public static let expectedSHA256Hex = "2976aa0d70a830b39c71ef76b61a33dcd25149d1b4c618c5ddf9eb593f079405"
    private static let hmacKeySize = 16
    private static let registTableSize = 512
    private static let sessionTableSize = 0x70 * 0x20
    public static let totalSize = hmacKeySize + (2 * registTableSize) + (2 * sessionTableSize)

    public let hmacKey: [UInt8]
    public let registKeys0: [UInt8]
    public let registKeys1: [UInt8]
    public let sessionKeysA: [UInt8]
    public let sessionKeysB: [UInt8]

    public static let `default`: PSRpCryptTables = {
        do {
            return try loadDefault()
        } catch {
            fatalError("Unable to load embedded rpcrypt-tables.bin: \(error)")
        }
    }()

    public static func loadDefault() throws -> PSRpCryptTables {
        guard let url = Bundle.module.url(forResource: "rpcrypt-tables", withExtension: "bin") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let data = try Data(contentsOf: url)
        return try PSRpCryptTables(data: data)
    }

    public init(data: Data) throws {
        guard data.count == Self.totalSize else {
            throw NSError(
                domain: "org.prismplay.playstation",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid rpcrypt-tables.bin size (\(data.count))."]
            )
        }
        let digest = SHA256.hash(data: data)
        let digestHex = digest.map { String(format: "%02x", $0) }.joined()
        guard digestHex == Self.expectedSHA256Hex else {
            throw NSError(
                domain: "org.prismplay.playstation",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "rpcrypt-tables.bin SHA-256 verification failed."]
            )
        }
        let bytes = [UInt8](data)
        let o1 = Self.hmacKeySize
        let o2 = o1 + Self.registTableSize
        let o3 = o2 + Self.registTableSize
        let o4 = o3 + Self.sessionTableSize
        self.hmacKey = Array(bytes[0 ..< o1])
        self.registKeys0 = Array(bytes[o1 ..< o2])
        self.registKeys1 = Array(bytes[o2 ..< o3])
        self.sessionKeysA = Array(bytes[o3 ..< o4])
        self.sessionKeysB = Array(bytes[o4 ..< Self.totalSize])
    }
}

public enum PSAES128ECB {
    public static func encryptBlock(_ block: [UInt8], key: [UInt8]) -> [UInt8] {
        encryptBlocks(block, key: key)
    }

    public static func encryptBlocks(_ input: [UInt8], key: [UInt8]) -> [UInt8] {
        precondition(key.count == kCCKeySizeAES128)
        precondition(input.count % kCCBlockSizeAES128 == 0)
        var out = [UInt8](repeating: 0, count: input.count)
        var outLen = 0
        let status = key.withUnsafeBytes { keyPtr in
            input.withUnsafeBytes { inPtr in
                out.withUnsafeMutableBytes { outPtr in
                    CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyPtr.baseAddress,
                        kCCKeySizeAES128,
                        nil,
                        inPtr.baseAddress,
                        input.count,
                        outPtr.baseAddress,
                        input.count,
                        &outLen
                    )
                }
            }
        }
        precondition(status == kCCSuccess && outLen == input.count)
        return out
    }
}

// MARK: - RP Crypt (AES-128-CFB128 for Registration, Ctrl, Launch Spec)

public struct PSRpCipher: Sendable {
    public static let keySize = 16
    private static let tableStride = 0x20
    private static let sessionTableEntrySize = 0x70

    public let bright: [UInt8]
    public let ambassador: [UInt8]
    private let hmacKey: [UInt8]

    public init(bright: [UInt8], ambassador: [UInt8], hmacKey: [UInt8]) {
        precondition(bright.count == Self.keySize)
        precondition(ambassador.count == Self.keySize)
        precondition(hmacKey.count == Self.keySize)
        self.bright = bright
        self.ambassador = ambassador
        self.hmacKey = hmacKey
    }

    public static func forRegistration(
        tables: PSRpCryptTables = .default,
        ambassador: [UInt8],
        keyOffset: Int,
        pin: UInt32
    ) -> PSRpCipher {
        precondition(ambassador.count == keySize && (0 ..< tableStride).contains(keyOffset))
        var bright = [UInt8](repeating: 0, count: keySize)
        for i in 0 ..< keySize {
            bright[i] = tables.registKeys0[(i * tableStride) + keyOffset]
        }
        var pinBE = pin.bigEndian
        withUnsafeBytes(of: &pinBE) { raw in
            for i in 0 ..< 4 {
                bright[12 + i] ^= raw[i]
            }
        }
        return PSRpCipher(bright: bright, ambassador: ambassador, hmacKey: tables.hmacKey)
    }

    public static func forSession(
        tables: PSRpCryptTables = .default,
        nonce: [UInt8],
        morning: [UInt8]
    ) -> PSRpCipher {
        precondition(nonce.count == keySize && morning.count == keySize)
        let kaOffset = Int(nonce[0] >> 3) * sessionTableEntrySize
        let kbOffset = Int(nonce[7] >> 3) * sessionTableEntrySize
        var ambassador = [UInt8](repeating: 0, count: keySize)
        var bright = [UInt8](repeating: 0, count: keySize)
        for i in 0 ..< keySize {
            let idx = UInt8(i)
            ambassador[i] = (nonce[i] &- 0x2D &- idx) ^ tables.sessionKeysA[kaOffset + i]
            bright[i] = (morning[i] &+ 0x18 &+ idx) ^ nonce[i] ^ tables.sessionKeysB[kbOffset + i]
        }
        return PSRpCipher(bright: bright, ambassador: ambassador, hmacKey: tables.hmacKey)
    }

    public static func aeropause(
        tables: PSRpCryptTables = .default,
        ambassador: [UInt8],
        keyOffset: Int
    ) -> [UInt8] {
        precondition(ambassador.count == keySize && (0 ..< tableStride).contains(keyOffset))
        var out = [UInt8](repeating: 0, count: keySize)
        for i in 0 ..< keySize {
            let idx = UInt8(i)
            out[i] = (ambassador[i] ^ tables.registKeys1[(i * tableStride) + keyOffset]) &+ 0xD3 &+ idx
        }
        return out
    }

    public static func forPSNRegistration(
        tables: PSRpCryptTables = .default,
        data1: [UInt8],
        data2: [UInt8],
        customData1First16: [UInt8],
        keyOffset: Int
    ) -> PSRpCipher {
        precondition(
            data1.count == keySize
                && data2.count == keySize
                && customData1First16.count == keySize
                && (0 ..< tableStride).contains(keyOffset)
        )
        let tempCipher = PSRpCipher(bright: data1, ambassador: data2, hmacKey: tables.hmacKey)
        let e = [UInt8](tempCipher.encrypt(counter: 0, plaintext: Data(customData1First16)))
        var bright = [UInt8](repeating: 0, count: keySize)
        for i in 0 ..< keySize {
            bright[i] = tables.registKeys0[(i * tableStride) + keyOffset] ^ e[i]
        }
        return PSRpCipher(bright: bright, ambassador: data2, hmacKey: tables.hmacKey)
    }

    public static func psnAeropause(
        tables: PSRpCryptTables = .default,
        ambassador: [UInt8],
        keyOffset: Int
    ) -> [UInt8] {
        precondition(ambassador.count == keySize && (0 ..< tableStride).contains(keyOffset))
        var out = [UInt8](repeating: 0, count: keySize)
        for i in 0 ..< keySize {
            let idx = UInt8(i)
            out[i] = (ambassador[i] &- idx &+ 0x2B) ^ tables.registKeys1[(i * tableStride) + keyOffset]
        }
        return out
    }

    public func computeIV(counter: UInt64) -> [UInt8] {
        var input = ambassador
        var be = counter.bigEndian
        withUnsafeBytes(of: &be) { input.append(contentsOf: $0) }
        let mac = HMAC<SHA256>.authenticationCode(for: input, using: SymmetricKey(data: hmacKey))
        return Array(mac.prefix(Self.keySize))
    }

    public func encrypt(counter: UInt64, plaintext: Data) -> Data {
        transform(counter: counter, input: [UInt8](plaintext), encrypt: true)
    }

    public func decrypt(counter: UInt64, ciphertext: Data) -> Data {
        transform(counter: counter, input: [UInt8](ciphertext), encrypt: false)
    }

    private func transform(counter: UInt64, input: [UInt8], encrypt: Bool) -> Data {
        var output = [UInt8](repeating: 0, count: input.count)
        var feedback = computeIV(counter: counter)
        var offset = 0
        while offset < input.count {
            let keystream = PSAES128ECB.encryptBlock(feedback, key: bright)
            let len = min(Self.keySize, input.count - offset)
            for i in 0 ..< len {
                output[offset + i] = input[offset + i] ^ keystream[i]
            }
            if len == Self.keySize {
                feedback = encrypt
                    ? Array(output[offset ..< (offset + len)])
                    : Array(input[offset ..< (offset + len)])
            }
            offset += len
        }
        return Data(output)
    }
}

// MARK: - secp256k1 & ECDH

/// Clean-room pure-Swift secp256k1 field/group math for Takion BIG/BANG ECDH.
public enum PSSecp256k1 {
    public struct U256: Equatable, Sendable {
        public var w0: UInt64
        public var w1: UInt64
        public var w2: UInt64
        public var w3: UInt64

        public static let zero = U256(w0: 0, w1: 0, w2: 0, w3: 0)
        public static let one = U256(w0: 1, w1: 0, w2: 0, w3: 0)

        public init(w0: UInt64, w1: UInt64, w2: UInt64, w3: UInt64) {
            self.w0 = w0
            self.w1 = w1
            self.w2 = w2
            self.w3 = w3
        }

        public init?(bigEndianData data: Data) {
            guard data.count == 32 else { return nil }
            let b = [UInt8](data)
            func readBE(_ start: Int) -> UInt64 {
                (UInt64(b[start]) << 56) | (UInt64(b[start + 1]) << 48) |
                (UInt64(b[start + 2]) << 40) | (UInt64(b[start + 3]) << 32) |
                (UInt64(b[start + 4]) << 24) | (UInt64(b[start + 5]) << 16) |
                (UInt64(b[start + 6]) << 8) | UInt64(b[start + 7])
            }
            self.w3 = readBE(0)
            self.w2 = readBE(8)
            self.w1 = readBE(16)
            self.w0 = readBE(24)
        }

        public var bigEndianData: Data {
            var out = Data(capacity: 32)
            for limb in [w3, w2, w1, w0] {
                var be = limb.bigEndian
                withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
            }
            return out
        }

        public var isZero: Bool {
            w0 == 0 && w1 == 0 && w2 == 0 && w3 == 0
        }

        public static func < (lhs: U256, rhs: U256) -> Bool {
            if lhs.w3 != rhs.w3 { return lhs.w3 < rhs.w3 }
            if lhs.w2 != rhs.w2 { return lhs.w2 < rhs.w2 }
            if lhs.w1 != rhs.w1 { return lhs.w1 < rhs.w1 }
            return lhs.w0 < rhs.w0
        }

        public static func >= (lhs: U256, rhs: U256) -> Bool {
            !(lhs < rhs)
        }

        public func bit(at index: Int) -> Bool {
            let limb = switch index / 64 {
            case 0: w0
            case 1: w1
            case 2: w2
            default: w3
            }
            return ((limb >> (index % 64)) & 1) != 0
        }
    }

    /// secp256k1 field prime p = 2^256 - 2^32 - 977
    public static let p = U256(
        w0: 0xFFFFFFFE_FFFFFC2F,
        w1: 0xFFFFFFFF_FFFFFFFF,
        w2: 0xFFFFFFFF_FFFFFFFF,
        w3: 0xFFFFFFFF_FFFFFFFF
    )

    /// secp256k1 curve order n
    public static let n = U256(
        w0: 0xBFD25E8C_D0364141,
        w1: 0xBAAEDCE6_AF48A03B,
        w2: 0xFFFFFFFF_FFFFFFFE,
        w3: 0xFFFFFFFF_FFFFFFFF
    )

    public static let gx = U256(
        w0: 0x59F2815B_16F81798,
        w1: 0x029BFCDB_2DCE28D9,
        w2: 0x55A06295_CE870B07,
        w3: 0x79BE667E_F9DCBBAC
    )

    public static let gy = U256(
        w0: 0x9C47D08F_FB10D4B8,
        w1: 0xFD17B448_A6855419,
        w2: 0x5DA4FBFC_0E1108A8,
        w3: 0x483ADA77_26A3C465
    )

    private struct JacobianPoint {
        var x: U256
        var y: U256
        var z: U256
        var isInfinity: Bool { z.isZero }
        static let infinity = JacobianPoint(x: .one, y: .one, z: .zero)
    }

    @inline(__always)
    private static func addRaw(_ a: U256, _ b: U256) -> (U256, carry: UInt64) {
        let (s0, c0) = a.w0.addingReportingOverflow(b.w0)
        let (s1a, c1a) = a.w1.addingReportingOverflow(b.w1)
        let (s1, c1b) = s1a.addingReportingOverflow(c0 ? 1 : 0)
        let c1 = c1a || c1b
        let (s2a, c2a) = a.w2.addingReportingOverflow(b.w2)
        let (s2, c2b) = s2a.addingReportingOverflow(c1 ? 1 : 0)
        let c2 = c2a || c2b
        let (s3a, c3a) = a.w3.addingReportingOverflow(b.w3)
        let (s3, c3b) = s3a.addingReportingOverflow(c2 ? 1 : 0)
        let c3 = (c3a || c3b) ? UInt64(1) : 0
        return (U256(w0: s0, w1: s1, w2: s2, w3: s3), c3)
    }

    @inline(__always)
    private static func subRaw(_ a: U256, _ b: U256) -> (U256, borrow: Bool) {
        let (d0, b0) = a.w0.subtractingReportingOverflow(b.w0)
        let (d1a, b1a) = a.w1.subtractingReportingOverflow(b.w1)
        let (d1, b1b) = d1a.subtractingReportingOverflow(b0 ? 1 : 0)
        let b1 = b1a || b1b
        let (d2a, b2a) = a.w2.subtractingReportingOverflow(b.w2)
        let (d2, b2b) = d2a.subtractingReportingOverflow(b1 ? 1 : 0)
        let b2 = b2a || b2b
        let (d3a, b3a) = a.w3.subtractingReportingOverflow(b.w3)
        let (d3, b3b) = d3a.subtractingReportingOverflow(b2 ? 1 : 0)
        return (U256(w0: d0, w1: d1, w2: d2, w3: d3), b3a || b3b)
    }

    @inline(__always)
    private static func modAdd(_ a: U256, _ b: U256) -> U256 {
        let (sum, carry) = addRaw(a, b)
        if carry != 0 || sum >= p {
            return subRaw(sum, p).0
        }
        return sum
    }

    @inline(__always)
    private static func modSub(_ a: U256, _ b: U256) -> U256 {
        let (diff, borrow) = subRaw(a, b)
        return borrow ? addRaw(diff, p).0 : diff
    }

    private static func modMul(_ a: U256, _ b: U256) -> U256 {
        // 4x4 -> 8-limb 512-bit product
        var t0: UInt64 = 0, t1: UInt64 = 0, t2: UInt64 = 0, t3: UInt64 = 0
        var t4: UInt64 = 0, t5: UInt64 = 0, t6: UInt64 = 0, t7: UInt64 = 0

        let aArr = (a.w0, a.w1, a.w2, a.w3)
        let bArr = (b.w0, b.w1, b.w2, b.w3)

        @inline(__always)
        func mulAccRow(_ ai: UInt64, _ shift: Int) {
            var r = [UInt64](repeating: 0, count: 8)
            r[0] = t0; r[1] = t1; r[2] = t2; r[3] = t3
            r[4] = t4; r[5] = t5; r[6] = t6; r[7] = t7
            let bLimbs = [bArr.0, bArr.1, bArr.2, bArr.3]
            var carry: UInt64 = 0
            for j in 0 ..< 4 {
                let (hi, lo) = ai.multipliedFullWidth(by: bLimbs[j])
                let (s1, c1) = r[shift + j].addingReportingOverflow(lo)
                let (s2, c2) = s1.addingReportingOverflow(carry)
                r[shift + j] = s2
                let (cHi, c3) = hi.addingReportingOverflow((c1 ? 1 : 0) + (c2 ? 1 : 0))
                _ = c3
                carry = cHi
            }
            var idx = shift + 4
            while carry != 0 && idx < 8 {
                let (s, c) = r[idx].addingReportingOverflow(carry)
                r[idx] = s
                carry = c ? 1 : 0
                idx += 1
            }
            t0 = r[0]; t1 = r[1]; t2 = r[2]; t3 = r[3]
            t4 = r[4]; t5 = r[5]; t6 = r[6]; t7 = r[7]
        }

        mulAccRow(aArr.0, 0)
        mulAccRow(aArr.1, 1)
        mulAccRow(aArr.2, 2)
        mulAccRow(aArr.3, 3)

        // Reduce mod p = 2^256 - 0x1000003D1 (c_const = 2^32 + 977 = 0x1000003D1)
        let cConst: UInt64 = 0x1_0000_03D1
        let hi = [t4, t5, t6, t7]
        var u = [t0, t1, t2, t3, 0]
        var carry: UInt64 = 0
        for i in 0 ..< 4 {
            let (pHi, pLo) = hi[i].multipliedFullWidth(by: cConst)
            let (s1, c1) = u[i].addingReportingOverflow(pLo)
            let (s2, c2) = s1.addingReportingOverflow(carry)
            u[i] = s2
            carry = pHi &+ (c1 ? 1 : 0) &+ (c2 ? 1 : 0)
        }
        u[4] = carry

        // Fold u[4] (<= 34 bits) back into u[0..3]
        if u[4] != 0 {
            let (pHi, pLo) = u[4].multipliedFullWidth(by: cConst)
            let (s0, c0) = u[0].addingReportingOverflow(pLo)
            u[0] = s0
            let (s1, c1) = u[1].addingReportingOverflow(pHi &+ (c0 ? 1 : 0))
            u[1] = s1
            if c1 {
                let (s2, c2) = u[2].addingReportingOverflow(1)
                u[2] = s2
                if c2 {
                    let (s3, c3) = u[3].addingReportingOverflow(1)
                    u[3] = s3
                    if c3 {
                        // Extra overflow by 2^256 ≡ cConst mod p
                        var res = U256(w0: u[0], w1: u[1], w2: u[2], w3: u[3])
                        res = addRaw(res, U256(w0: cConst, w1: 0, w2: 0, w3: 0)).0
                        while res >= p { res = subRaw(res, p).0 }
                        return res
                    }
                }
            }
        }

        var res = U256(w0: u[0], w1: u[1], w2: u[2], w3: u[3])
        while res >= p {
            res = subRaw(res, p).0
        }
        return res
    }

    @inline(__always)
    private static func modSqr(_ a: U256) -> U256 {
        modMul(a, a)
    }

    /// Fermat modular inverse a^(p-2) mod p for secp256k1 prime p.
    private static func modInverse(_ a: U256) -> U256 {
        // p - 2 = 0xFFFFFFFF_FFFFFFFF_FFFFFFFF_FFFFFFFF_FFFFFFFF_FFFFFFFF_FFFFFFFE_FFFFFC2D
        let exp = U256(
            w0: 0xFFFFFFFE_FFFFFC2D,
            w1: 0xFFFFFFFF_FFFFFFFF,
            w2: 0xFFFFFFFF_FFFFFFFF,
            w3: 0xFFFFFFFF_FFFFFFFF
        )
        var result = U256.one
        var base = a
        for bit in 0 ..< 256 {
            if exp.bit(at: bit) {
                result = modMul(result, base)
            }
            base = modSqr(base)
        }
        return result
    }

    private static func pointDouble(_ a: JacobianPoint) -> JacobianPoint {
        if a.isInfinity || a.y.isZero {
            return .infinity
        }
        let y2 = modSqr(a.y)
        let y4 = modSqr(y2)
        let x2 = modSqr(a.x)
        let s = modMul(a.x, y2)
        let s4 = modAdd(modAdd(s, s), modAdd(s, s)) // 4*x*y^2
        let m = modAdd(modAdd(x2, x2), x2) // 3*x^2
        let x3 = modSub(modSqr(m), modAdd(s4, s4))
        let y4x8 = {
            let t2 = modAdd(y4, y4)
            let t4 = modAdd(t2, t2)
            return modAdd(t4, t4)
        }()
        let y3 = modSub(modMul(m, modSub(s4, x3)), y4x8)
        let z3 = modMul(modAdd(a.y, a.y), a.z)
        return JacobianPoint(x: x3, y: y3, z: z3)
    }

    private static func pointAdd(_ a: JacobianPoint, _ b: JacobianPoint) -> JacobianPoint {
        if a.isInfinity { return b }
        if b.isInfinity { return a }

        let z1z1 = modSqr(a.z)
        let z2z2 = modSqr(b.z)
        let u1 = modMul(a.x, z2z2)
        let u2 = modMul(b.x, z1z1)
        let s1 = modMul(a.y, modMul(b.z, z2z2))
        let s2 = modMul(b.y, modMul(a.z, z1z1))

        if u1 == u2 {
            if s1 != s2 {
                return .infinity
            }
            return pointDouble(a)
        }

        let h = modSub(u2, u1)
        let r = modSub(s2, s1)
        let h2 = modSqr(h)
        let h3 = modMul(h, h2)
        let u1h2 = modMul(u1, h2)
        let x3 = modSub(modSub(modSqr(r), h3), modAdd(u1h2, u1h2))
        let y3 = modSub(modMul(r, modSub(u1h2, x3)), modMul(s1, h3))
        let z3 = modMul(h, modMul(a.z, b.z))
        return JacobianPoint(x: x3, y: y3, z: z3)
    }

    private static func scalarMultiply(scalar: U256, point: JacobianPoint) -> (x: U256, y: U256)? {
        var acc = JacobianPoint.infinity
        for bit in (0 ..< 256).reversed() {
            if !acc.isInfinity {
                acc = pointDouble(acc)
            }
            if scalar.bit(at: bit) {
                acc = pointAdd(acc, point)
            }
        }
        guard !acc.isInfinity else { return nil }
        let zInv = modInverse(acc.z)
        let zInv2 = modSqr(zInv)
        let zInv3 = modMul(zInv2, zInv)
        return (modMul(acc.x, zInv2), modMul(acc.y, zInv3))
    }

    public static func isValidPoint(x: U256, y: U256) -> Bool {
        guard x < p, y < p, !x.isZero || !y.isZero else { return false }
        let lhs = modSqr(y)
        let x3 = modMul(modSqr(x), x)
        let rhs = modAdd(x3, U256(w0: 7, w1: 0, w2: 0, w3: 0))
        return lhs == rhs
    }

    public static func generatePrivateKey() -> U256 {
        while true {
            var bytes = [UInt8](repeating: 0, count: 32)
            _ = SecRandomCopyBytes(kSecRandomDefault, 32, &bytes)
            if let k = U256(bigEndianData: Data(bytes)), !k.isZero, k < n {
                return k
            }
        }
    }

    public static func publicKey(forPrivateKey scalar: U256) -> Data? {
        let g = JacobianPoint(x: gx, y: gy, z: .one)
        guard let pt = scalarMultiply(scalar: scalar, point: g) else { return nil }
        var out = Data([0x04])
        out.append(pt.x.bigEndianData)
        out.append(pt.y.bigEndianData)
        return out
    }

    public static func sharedSecret(privateKey: U256, remotePublicKeySEC1: Data) -> Data? {
        guard remotePublicKeySEC1.count == 65,
              remotePublicKeySEC1[0] == 0x04,
              let rx = U256(bigEndianData: remotePublicKeySEC1.subdata(in: 1 ..< 33)),
              let ry = U256(bigEndianData: remotePublicKeySEC1.subdata(in: 33 ..< 65)),
              isValidPoint(x: rx, y: ry)
        else {
            return nil
        }
        let remotePt = JacobianPoint(x: rx, y: ry, z: .one)
        return scalarMultiply(scalar: privateKey, point: remotePt)?.x.bigEndianData
    }
}

public struct PSStreamKeyExchange: Sendable {
    public static let publicKeySize = 65
    public static let signatureSize = 32
    public static let secretSize = 32

    private let privateKey: PSSecp256k1.U256
    public let publicKey: Data

    public init() {
        var priv = PSSecp256k1.generatePrivateKey()
        var pub = PSSecp256k1.publicKey(forPrivateKey: priv)
        while pub == nil {
            priv = PSSecp256k1.generatePrivateKey()
            pub = PSSecp256k1.publicKey(forPrivateKey: priv)
        }
        self.privateKey = priv
        self.publicKey = pub!
    }

    public init(privateKey: PSSecp256k1.U256) throws {
        guard !privateKey.isZero, privateKey < PSSecp256k1.n,
              let pub = PSSecp256k1.publicKey(forPrivateKey: privateKey)
        else {
            throw NSError(domain: "org.prismplay.playstation", code: -10, userInfo: [NSLocalizedDescriptionKey: "Invalid secp256k1 private key."])
        }
        self.privateKey = privateKey
        self.publicKey = pub
    }

    public static func sign(handshakeKey: Data, publicKey: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: publicKey, using: SymmetricKey(data: handshakeKey)))
    }

    public func deriveSecret(
        remotePublicKey: Data,
        remoteSignature: Data,
        handshakeKey: Data
    ) throws -> Data {
        let expected = Self.sign(handshakeKey: handshakeKey, publicKey: remotePublicKey)
        guard expected.count == remoteSignature.count,
              zip(expected, remoteSignature).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0
        else {
            throw NSError(domain: "org.prismplay.playstation", code: -11, userInfo: [NSLocalizedDescriptionKey: "Console ECDH public key signature mismatch."])
        }
        guard let secret = PSSecp256k1.sharedSecret(privateKey: privateKey, remotePublicKeySEC1: remotePublicKey) else {
            throw NSError(domain: "org.prismplay.playstation", code: -12, userInfo: [NSLocalizedDescriptionKey: "Invalid console secp256k1 public key."])
        }
        return secret
    }
}

// MARK: - GHASH & GKCrypt (Takion Stream Encryption / GMAC)

/// GHASH over GF(2^128) with 4-bit Shoup table multiplication supporting 16-byte GMAC IVs.
public struct PSGHash: Sendable {
    private static let reduction: [UInt64] = [
        0x0000, 0x1C20, 0x3840, 0x2460, 0x7080, 0x6CA0, 0x48C0, 0x54E0,
        0xE100, 0xFD20, 0xD940, 0xC560, 0x9180, 0x8DA0, 0xA9C0, 0xB5E0,
    ]

    private var tableHigh = [UInt64](repeating: 0, count: 16)
    private var tableLow = [UInt64](repeating: 0, count: 16)
    private var stateHigh: UInt64 = 0
    private var stateLow: UInt64 = 0

    public init(hashKey: [UInt8]) {
        precondition(hashKey.count == 16)
        var high = Self.readU64BE(hashKey, offset: 0)
        var low = Self.readU64BE(hashKey, offset: 8)
        tableHigh[8] = high
        tableLow[8] = low

        var i = 4
        while i > 0 {
            let carry: UInt64 = (low & 1) != 0 ? 0xE100_0000_0000_0000 : 0
            low = (high << 63) | (low >> 1)
            high = (high >> 1) ^ carry
            tableHigh[i] = high
            tableLow[i] = low
            i >>= 1
        }

        var step = 2
        while step < 16 {
            for j in 1 ..< step {
                tableHigh[step + j] = tableHigh[step] ^ tableHigh[j]
                tableLow[step + j] = tableLow[step] ^ tableLow[j]
            }
            step <<= 1
        }
    }

    public mutating func reset() {
        stateHigh = 0
        stateLow = 0
    }

    public mutating func update(_ data: UnsafeBufferPointer<UInt8>) {
        var offset = 0
        var block = [UInt8](repeating: 0, count: 16)
        while offset < data.count {
            let len = min(16, data.count - offset)
            for i in 0 ..< len { block[i] = data[offset + i] }
            if len < 16 {
                for i in len ..< 16 { block[i] = 0 }
            }
            stateHigh ^= Self.readU64BE(block, offset: 0)
            stateLow ^= Self.readU64BE(block, offset: 8)
            multiply()
            offset += len
        }
    }

    public mutating func update(_ data: [UInt8]) {
        data.withUnsafeBufferPointer { update($0) }
    }

    public mutating func updateLengths(aadBits: UInt64, ciphertextBits: UInt64) {
        stateHigh ^= aadBits
        stateLow ^= ciphertextBits
        multiply()
    }

    public func result() -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 16)
        Self.writeU64BE(&out, offset: 0, value: stateHigh)
        Self.writeU64BE(&out, offset: 8, value: stateLow)
        return out
    }

    private mutating func multiply() {
        var x = [UInt8](repeating: 0, count: 16)
        Self.writeU64BE(&x, offset: 0, value: stateHigh)
        Self.writeU64BE(&x, offset: 8, value: stateLow)

        let startNibble = Int(x[15] & 0x0F)
        var high = tableHigh[startNibble]
        var low = tableLow[startNibble]

        for i in stride(from: 15, through: 0, by: -1) {
            let lo = Int(x[i] & 0x0F)
            let hi = Int(x[i] >> 4)

            if i != 15 {
                let rem = Int(low & 0x0F)
                low = (high << 60) | (low >> 4)
                high = (high >> 4) ^ (Self.reduction[rem] << 48)
                high ^= tableHigh[lo]
                low ^= tableLow[lo]
            }

            let rem = Int(low & 0x0F)
            low = (high << 60) | (low >> 4)
            high = (high >> 4) ^ (Self.reduction[rem] << 48)
            high ^= tableHigh[hi]
            low ^= tableLow[hi]
        }

        stateHigh = high
        stateLow = low
    }

    @inline(__always)
    private static func readU64BE(_ buf: [UInt8], offset: Int) -> UInt64 {
        (UInt64(buf[offset]) << 56) | (UInt64(buf[offset + 1]) << 48) |
        (UInt64(buf[offset + 2]) << 40) | (UInt64(buf[offset + 3]) << 32) |
        (UInt64(buf[offset + 4]) << 24) | (UInt64(buf[offset + 5]) << 16) |
        (UInt64(buf[offset + 6]) << 8) | UInt64(buf[offset + 7])
    }

    @inline(__always)
    private static func writeU64BE(_ buf: inout [UInt8], offset: Int, value: UInt64) {
        buf[offset] = UInt8((value >> 56) & 0xFF)
        buf[offset + 1] = UInt8((value >> 48) & 0xFF)
        buf[offset + 2] = UInt8((value >> 40) & 0xFF)
        buf[offset + 3] = UInt8((value >> 32) & 0xFF)
        buf[offset + 4] = UInt8((value >> 24) & 0xFF)
        buf[offset + 5] = UInt8((value >> 16) & 0xFF)
        buf[offset + 6] = UInt8((value >> 8) & 0xFF)
        buf[offset + 7] = UInt8(value & 0xFF)
    }
}

public final class PSKeyPosTracker: @unchecked Sendable {
    private var previous: UInt64 = 0
    private let lock = Mutex<Void>(())

    public init() {}

    public func resolve(low: UInt32) -> UInt64 {
        lock.withLock { _ in
            let prevLow = UInt32(truncatingIfNeeded: previous)
            var high = UInt32(truncatingIfNeeded: previous >> 32)
            let delta = Int32(bitPattern: low &- prevLow)
            if delta > 0 && low < prevLow {
                high &+= 1
            } else if delta < 0 && low > prevLow && high > 0 {
                high &-= 1
            }
            return (UInt64(high) << 32) | UInt64(low)
        }
    }

    public func commit(_ keyPos: UInt64) {
        lock.withLock { _ in
            previous = keyPos
        }
    }
}

/// Takion stream cipher and rotating 4-byte GMAC authenticator.
public final class PSGkCrypt: @unchecked Sendable {
    public static let blockSize = 16
    public static let gmacSize = 4
    public static let localIndex: UInt8 = 2
    public static let remoteIndex: UInt8 = 3
    private static let gmacKeyRefreshKeyPos: UInt64 = 45_000
    private static let gmacKeyRefreshIvOffset: UInt64 = 44_910

    public let keyBase: [UInt8]
    public let iv: [UInt8]
    public let gmacKeyBase: [UInt8]

    private struct GmacState {
        var keyIndex: UInt64 = 0
        var gmacKey: [UInt8]
        var gmacHash: PSGHash
    }

    private let gmacLock: Mutex<GmacState>

    public init(index: UInt8, handshakeKey: Data, ecdhSecret: Data) {
        var deriveInput = Data([0x01, index, 0x00])
        deriveInput.append(handshakeKey)
        deriveInput.append(contentsOf: [0x01, 0x00])
        let h = Array(HMAC<SHA256>.authenticationCode(for: deriveInput, using: SymmetricKey(data: ecdhSecret)))
        let kb = Array(h[0 ..< 16])
        let initialIV = Array(h[16 ..< 32])
        self.keyBase = kb
        self.iv = initialIV
        let baseGmac = Self.deriveGmacKey(key: kb, iv: initialIV, index: 0)
        self.gmacKeyBase = baseGmac
        let hashKey = PSAES128ECB.encryptBlock([UInt8](repeating: 0, count: 16), key: baseGmac)
        self.gmacLock = Mutex(GmacState(keyIndex: 0, gmacKey: baseGmac, gmacHash: PSGHash(hashKey: hashKey)))
    }

    public func transform(keyPos: UInt64, data: inout [UInt8], range: Range<Int>? = nil) {
        let targetRange = range ?? (0 ..< data.count)
        guard !targetRange.isEmpty else { return }
        let skip = Int(keyPos % UInt64(Self.blockSize))
        let count = targetRange.count
        let blocks = (skip + count + Self.blockSize - 1) / Self.blockSize
        var counterBlocks = [UInt8](repeating: 0, count: blocks * Self.blockSize)
        let firstBlock = keyPos / UInt64(Self.blockSize)
        for b in 0 ..< blocks {
            let blockIV = Self.counterAdd(iv, addend: firstBlock + UInt64(b))
            let dst = b * Self.blockSize
            for i in 0 ..< Self.blockSize {
                counterBlocks[dst + i] = blockIV[i]
            }
        }
        let keystream = PSAES128ECB.encryptBlocks(counterBlocks, key: keyBase)
        for i in 0 ..< count {
            data[targetRange.lowerBound + i] ^= keystream[skip + i]
        }
    }

    public func computeGmac(keyPos: UInt64, datagram: [UInt8]) -> [UInt8] {
        let packetIV = Self.counterAdd(iv, addend: keyPos / UInt64(Self.blockSize))
        let keyIndex = (keyPos > 0 ? keyPos - 1 : 0) / Self.gmacKeyRefreshKeyPos

        return gmacLock.withLock { state in
            if keyIndex == state.keyIndex {
                return Self.computeGmac(key: state.gmacKey, hash: &state.gmacHash, iv: packetIV, aad: datagram)
            }
            let newKey = keyIndex == 0 ? gmacKeyBase : Self.deriveGmacKey(key: gmacKeyBase, iv: iv, index: keyIndex)
            let hashKey = PSAES128ECB.encryptBlock([UInt8](repeating: 0, count: 16), key: newKey)
            var newHash = PSGHash(hashKey: hashKey)
            let tag = Self.computeGmac(key: newKey, hash: &newHash, iv: packetIV, aad: datagram)
            if keyIndex > state.keyIndex {
                state.keyIndex = keyIndex
                state.gmacKey = newKey
                state.gmacHash = newHash
            }
            return tag
        }
    }

    public static func counterAdd(_ base: [UInt8], addend: UInt64) -> [UInt8] {
        var low: UInt64 = 0
        var high: UInt64 = 0
        for i in 0 ..< 8 {
            low |= UInt64(base[i]) << (i * 8)
            high |= UInt64(base[8 + i]) << (i * 8)
        }
        let (sum, overflow) = low.addingReportingOverflow(addend)
        if overflow {
            high &+= 1
        }
        var out = [UInt8](repeating: 0, count: 16)
        for i in 0 ..< 8 {
            out[i] = UInt8((sum >> (i * 8)) & 0xFF)
            out[8 + i] = UInt8((high >> (i * 8)) & 0xFF)
        }
        return out
    }

    private static func deriveGmacKey(key: [UInt8], iv: [UInt8], index: UInt64) -> [UInt8] {
        var input = key
        input.append(contentsOf: counterAdd(iv, addend: index * gmacKeyRefreshIvOffset))
        let digest = Array(SHA256.hash(data: input))
        var out = [UInt8](repeating: 0, count: blockSize)
        for i in 0 ..< blockSize {
            out[i] = digest[i] ^ digest[blockSize + i]
        }
        return out
    }

    private static func computeGmac(key: [UInt8], hash: inout PSGHash, iv: [UInt8], aad: [UInt8]) -> [UInt8] {
        hash.reset()
        hash.update(iv)
        hash.updateLengths(aadBits: 0, ciphertextBits: UInt64(iv.count) * 8)
        let counter = hash.result()
        let mask = PSAES128ECB.encryptBlock(counter, key: key)

        hash.reset()
        hash.update(aad)
        hash.updateLengths(aadBits: UInt64(aad.count) * 8, ciphertextBits: 0)
        let tag = hash.result()

        return (0 ..< gmacSize).map { tag[$0] ^ mask[$0] }
    }
}
