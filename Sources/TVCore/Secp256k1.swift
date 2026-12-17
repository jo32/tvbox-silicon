import Foundation
import Security

/// ECDSA on the secp256k1 curve, just enough to sign a 32-byte hash and to name the public key: Aliyun Drive's API
/// wants each device to sign its requests with such a key (`AliyunFiles`). Apple's CryptoKit has only the NIST curves.
/// Plain 256-bit arithmetic on four 64-bit limbs, least significant first; it runs a few times per sign-in, so it
/// favours clarity over speed and doesn't guard against timing (the key only names this device to the drive).
enum Secp256k1 {
    typealias Number = [UInt64]

    static let p = number("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F")
    static let n = number("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141")
    static let g = Point(x: number("79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798"),
                        y: number("483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8"), z: one)
    static let zero: Number = [0, 0, 0, 0]
    static let one: Number = [1, 0, 0, 0]

    /// The public key of the 32-byte private key `secret`: X then Y, 32 bytes each. Nil for a key outside the curve's order.
    static func publicKey(_ secret: Data) -> Data? {
        let d = number(secret)
        guard secret.count == 32, !isZero(d), compare(d, n) < 0, let point = multiply(g, by: d).affine else { return nil }
        return bytes(point.x) + bytes(point.y)
    }

    /// Signs `hash` (32 bytes) with the private key `secret`: r, s (the lower of the two) and the recovery id, 65 bytes.
    static func sign(_ hash: Data, secret: Data, nonce: () -> Data = { random() }) -> Data? {
        let d = number(secret)
        guard hash.count == 32, secret.count == 32, !isZero(d), compare(d, n) < 0 else { return nil }
        let z = reduce(number(hash), modulus: n)
        for _ in 0..<64 {
            let k = number(nonce())
            guard !isZero(k), compare(k, n) < 0, let point = multiply(g, by: k).affine else { continue }
            var recovery: UInt8 = point.y[0] & 1 == 1 ? 1 : 0
            if compare(point.x, n) >= 0 { recovery += 2 }
            let r = reduce(point.x, modulus: n)
            guard !isZero(r) else { continue }
            var s = multiply(inverse(k, modulus: n), add(z, multiply(r, d, modulus: n), modulus: n), modulus: n)
            guard !isZero(s) else { continue }
            if compare(s, shiftedRight(n)) > 0 { s = subtract(n, s, modulus: n); recovery ^= 1 }
            return bytes(r) + bytes(s) + Data([recovery])
        }
        return nil
    }

    /// Whether `signature` (r and s, 64 or 65 bytes) signs `hash` for `publicKey` (X then Y). For tests.
    static func verify(_ signature: Data, hash: Data, publicKey: Data) -> Bool {
        guard signature.count >= 64, publicKey.count == 64, hash.count == 32 else { return false }
        let r = number(signature.prefix(32)), s = number(signature.dropFirst(32).prefix(32))
        guard !isZero(r), !isZero(s), compare(r, n) < 0, compare(s, n) < 0 else { return false }
        let q = Point(x: number(publicKey.prefix(32)), y: number(publicKey.suffix(32)), z: one)
        let w = inverse(s, modulus: n), z = reduce(number(hash), modulus: n)
        let sum = add(multiply(g, by: multiply(z, w, modulus: n)), multiply(q, by: multiply(r, w, modulus: n)))
        guard let point = sum.affine else { return false }
        return reduce(point.x, modulus: n) == r
    }

    static func random() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max) }
        }
        return Data(bytes)
    }

    // MARK: Points, in Jacobian coordinates (x / z², y / z³); z = 0 is the point at infinity.

    struct Point {
        var x: Number, y: Number, z: Number
        static let infinity = Point(x: one, y: one, z: zero)
        var isInfinity: Bool { isZero(z) }
        var affine: (x: Number, y: Number)? {
            guard !isInfinity else { return nil }
            let zi = inverse(z, modulus: p), zi2 = multiply(zi, zi, modulus: p)
            return (multiply(x, zi2, modulus: p), multiply(y, multiply(zi2, zi, modulus: p), modulus: p))
        }
    }

    static func double(_ a: Point) -> Point {
        guard !a.isInfinity, !isZero(a.y) else { return .infinity }
        let xx = square(a.x), yy = square(a.y), yyyy = square(yy)
        let d = twice(subtract(subtract(square(add(a.x, yy, modulus: p)), xx, modulus: p), yyyy, modulus: p))
        let e = add(twice(xx), xx, modulus: p), f = square(e)
        let x3 = subtract(f, twice(d), modulus: p)
        let y3 = subtract(multiply(e, subtract(d, x3, modulus: p), modulus: p), twice(twice(twice(yyyy))), modulus: p)
        let z3 = twice(multiply(a.y, a.z, modulus: p))
        return Point(x: x3, y: y3, z: z3)
    }

    static func add(_ a: Point, _ b: Point) -> Point {
        if a.isInfinity { return b }
        if b.isInfinity { return a }
        let z1z1 = square(a.z), z2z2 = square(b.z)
        let u1 = multiply(a.x, z2z2, modulus: p), u2 = multiply(b.x, z1z1, modulus: p)
        let s1 = multiply(a.y, multiply(b.z, z2z2, modulus: p), modulus: p), s2 = multiply(b.y, multiply(a.z, z1z1, modulus: p), modulus: p)
        let h = subtract(u2, u1, modulus: p), r = subtract(s2, s1, modulus: p)
        if isZero(h) { return isZero(r) ? double(a) : .infinity }
        let hh = square(h), hhh = multiply(h, hh, modulus: p), v = multiply(u1, hh, modulus: p)
        let x3 = subtract(subtract(square(r), hhh, modulus: p), twice(v), modulus: p)
        let y3 = subtract(multiply(r, subtract(v, x3, modulus: p), modulus: p), multiply(s1, hhh, modulus: p), modulus: p)
        let z3 = multiply(multiply(a.z, b.z, modulus: p), h, modulus: p)
        return Point(x: x3, y: y3, z: z3)
    }

    static func multiply(_ point: Point, by scalar: Number) -> Point {
        var result = Point.infinity
        for bit in stride(from: 255, through: 0, by: -1) {
            result = double(result)
            if scalar[bit / 64] >> UInt64(bit % 64) & 1 == 1 { result = add(result, point) }
        }
        return result
    }

    private static func square(_ a: Number) -> Number { multiply(a, a, modulus: p) }
    private static func twice(_ a: Number) -> Number { add(a, a, modulus: p) }

    // MARK: Numbers

    static func number(_ hex: String) -> Number {
        var bytes = [UInt8]()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return number(Data(bytes))
    }

    /// The number in big-endian `data` (up to 32 bytes).
    static func number(_ data: Data) -> Number {
        var limbs = zero
        for (offset, byte) in data.reversed().prefix(32).enumerated() { limbs[offset / 8] |= UInt64(byte) << UInt64(offset % 8 * 8) }
        return limbs
    }

    /// 32 big-endian bytes.
    static func bytes(_ a: Number) -> Data {
        Data((0..<32).map { offset in UInt8(truncatingIfNeeded: a[3 - offset / 8] >> UInt64((7 - offset % 8) * 8)) })
    }

    static func isZero(_ a: Number) -> Bool { a.allSatisfy { $0 == 0 } }

    static func compare(_ a: Number, _ b: Number) -> Int {
        for index in stride(from: 3, through: 0, by: -1) where a[index] != b[index] { return a[index] < b[index] ? -1 : 1 }
        return 0
    }

    private static func shiftedRight(_ a: Number) -> Number {
        (0..<4).map { index in a[index] >> 1 | (index < 3 ? a[index + 1] << 63 : 0) }
    }

    /// a + b over four limbs, and whether it carried out of them.
    private static func sum(_ a: Number, _ b: Number) -> (Number, Bool) {
        var result = zero, carry: UInt64 = 0
        for index in 0..<4 {
            let (partial, first) = a[index].addingReportingOverflow(b[index])
            let (total, second) = partial.addingReportingOverflow(carry)
            result[index] = total; carry = (first ? 1 : 0) + (second ? 1 : 0)
        }
        return (result, carry != 0)
    }

    /// a − b over four limbs, wrapping, and whether it borrowed.
    private static func difference(_ a: Number, _ b: Number) -> (Number, Bool) {
        var result = zero, borrow: UInt64 = 0
        for index in 0..<4 {
            let (partial, first) = a[index].subtractingReportingOverflow(b[index])
            let (total, second) = partial.subtractingReportingOverflow(borrow)
            result[index] = total; borrow = (first ? 1 : 0) + (second ? 1 : 0)
        }
        return (result, borrow != 0)
    }

    /// (a + b) mod m, for a and b below m.
    static func add(_ a: Number, _ b: Number, modulus m: Number) -> Number {
        let (total, carried) = sum(a, b)
        return carried || compare(total, m) >= 0 ? difference(total, m).0 : total
    }

    /// (a − b) mod m, for a and b below m.
    static func subtract(_ a: Number, _ b: Number, modulus m: Number) -> Number {
        let (result, borrowed) = difference(a, b)
        return borrowed ? sum(result, m).0 : result
    }

    static func multiply(_ a: Number, _ b: Number, modulus m: Number) -> Number { reduce(product(a, b), modulus: m) }

    /// The full product of two numbers of any length.
    private static func product(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        var result = [UInt64](repeating: 0, count: a.count + b.count)
        for i in a.indices {
            var carry: UInt64 = 0
            for j in b.indices {
                let (high, low) = a[i].multipliedFullWidth(by: b[j])
                let (withLow, first) = result[i + j].addingReportingOverflow(low)
                let (withCarry, second) = withLow.addingReportingOverflow(carry)
                result[i + j] = withCarry
                carry = high &+ (first ? 1 : 0) &+ (second ? 1 : 0)
            }
            var index = i + b.count
            while carry != 0, index < result.count {
                let (total, overflow) = result[index].addingReportingOverflow(carry)
                result[index] = total; carry = overflow ? 1 : 0; index += 1
            }
        }
        return result
    }

    /// `wide` (any length) mod m, for a 256-bit m whose 2²⁵⁶ − m is small (both of this curve's are): the part above
    /// 2²⁵⁶ folds back down as high × (2²⁵⁶ − m) until nothing is left above, then m comes off.
    static func reduce(_ wide: [UInt64], modulus m: Number) -> Number {
        let fold = difference(zero, m).0
        var value = wide
        while value.count > 4 {
            let high = Array(value[4...])
            if high.allSatisfy({ $0 == 0 }) { value = Array(value[0..<4]); break }
            var next = product(high, fold)
            var carry: UInt64 = 0
            for index in next.indices {
                let (withLow, first) = next[index].addingReportingOverflow(index < 4 ? value[index] : 0)
                let (total, second) = withLow.addingReportingOverflow(carry)
                next[index] = total; carry = (first ? 1 : 0) + (second ? 1 : 0)
            }
            if carry != 0 { next.append(carry) }
            while next.count > 4, next.last == 0 { next.removeLast() }
            if next.count < 4 { next += [UInt64](repeating: 0, count: 4 - next.count) }
            value = next
        }
        while compare(value, m) >= 0 { value = difference(value, m).0 }
        return value
    }

    /// a⁻¹ mod m, for a prime m: a^(m − 2).
    static func inverse(_ a: Number, modulus m: Number) -> Number {
        let exponent = difference(m, [2, 0, 0, 0]).0
        var result = one, base = reduce(a, modulus: m)
        for bit in 0..<256 {
            if exponent[bit / 64] >> UInt64(bit % 64) & 1 == 1 { result = multiply(result, base, modulus: m) }
            base = multiply(base, base, modulus: m)
        }
        return result
    }
}
