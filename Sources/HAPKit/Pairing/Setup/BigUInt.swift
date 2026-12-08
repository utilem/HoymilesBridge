/// Minimal arbitrary-precision unsigned integer, just enough for SRP-6a.
///
/// Limbs are stored little-endian (`limbs[0]` is the least significant word)
/// and always normalized, i.e. without trailing zero limbs. Zero is `[]`.
///
/// Note: the arithmetic is not constant-time. That is acceptable for a
/// learning project on a home LAN, but would need hardening for production.
struct BigUInt: Sendable, Equatable, Comparable {
    private(set) var limbs: [UInt64]

    init(limbs: [UInt64]) {
        self.limbs = limbs
        normalize()
    }

    init(_ value: UInt64) {
        self.init(limbs: [value])
    }

    /// Creates a number from big-endian bytes.
    init<C: Collection>(bytes: C) where C.Element == UInt8 {
        var limbs = [UInt64](repeating: 0, count: (bytes.count + 7) / 8)
        for (index, byte) in bytes.reversed().enumerated() {
            limbs[index / 8] |= UInt64(byte) << (UInt64(index % 8) * 8)
        }
        self.init(limbs: limbs)
    }

    /// Big-endian bytes without leading zeros (empty for zero).
    var bytes: [UInt8] {
        bytes(count: (bitWidth + 7) / 8)
    }

    /// Big-endian bytes left-padded with zeros to exactly `count` bytes.
    func bytes(count: Int) -> [UInt8] {
        precondition(count * 8 >= bitWidth, "value does not fit into \(count) bytes")
        var result = [UInt8](repeating: 0, count: count)
        for index in 0..<min(count, limbs.count * 8) {
            result[count - 1 - index] = UInt8(truncatingIfNeeded: limbs[index / 8] >> (UInt64(index % 8) * 8))
        }
        return result
    }

    var isZero: Bool { limbs.isEmpty }

    var bitWidth: Int {
        guard let top = limbs.last else { return 0 }
        return limbs.count * 64 - top.leadingZeroBitCount
    }

    func bit(_ index: Int) -> Bool {
        let limb = index / 64
        guard limb < limbs.count else { return false }
        return (limbs[limb] >> UInt64(index % 64)) & 1 == 1
    }

    private mutating func normalize() {
        while limbs.last == 0 { limbs.removeLast() }
    }

    static func < (lhs: BigUInt, rhs: BigUInt) -> Bool {
        compare(lhs.limbs, rhs.limbs) < 0
    }

    // MARK: - Arithmetic

    static func + (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        let count = max(lhs.limbs.count, rhs.limbs.count)
        var result = [UInt64](repeating: 0, count: count + 1)
        var carry = false
        for index in 0..<count {
            let a = index < lhs.limbs.count ? lhs.limbs[index] : 0
            let b = index < rhs.limbs.count ? rhs.limbs[index] : 0
            let (s1, c1) = a.addingReportingOverflow(b)
            let (s2, c2) = s1.addingReportingOverflow(carry ? 1 : 0)
            result[index] = s2
            carry = c1 || c2
        }
        result[count] = carry ? 1 : 0
        return BigUInt(limbs: result)
    }

    static func - (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        precondition(lhs >= rhs, "BigUInt subtraction underflow")
        var result = lhs.limbs
        subtract(&result, rhs.limbs)
        return BigUInt(limbs: result)
    }

    static func * (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        guard !lhs.isZero, !rhs.isZero else { return BigUInt(limbs: []) }
        var result = [UInt64](repeating: 0, count: lhs.limbs.count + rhs.limbs.count)
        for i in 0..<lhs.limbs.count {
            var carry: UInt64 = 0
            for j in 0..<rhs.limbs.count {
                let (hi, lo) = lhs.limbs[i].multipliedFullWidth(by: rhs.limbs[j])
                let (s1, c1) = result[i + j].addingReportingOverflow(lo)
                let (s2, c2) = s1.addingReportingOverflow(carry)
                result[i + j] = s2
                // a*b + t + carry <= 2^128 - 1, so this cannot overflow.
                carry = hi &+ (c1 ? 1 : 0) &+ (c2 ? 1 : 0)
            }
            result[i + rhs.limbs.count] = carry
        }
        return BigUInt(limbs: result)
    }

    /// Remainder via binary long division. Slow-ish, but only used outside hot loops.
    static func % (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        precondition(!rhs.isZero, "division by zero")
        guard lhs >= rhs else { return lhs }
        var remainder = [UInt64](repeating: 0, count: rhs.limbs.count + 1)
        for index in stride(from: lhs.bitWidth - 1, through: 0, by: -1) {
            shiftLeftOne(&remainder, carryIn: lhs.bit(index))
            if compare(remainder, rhs.limbs) >= 0 {
                subtract(&remainder, rhs.limbs)
            }
        }
        return BigUInt(limbs: remainder)
    }

    // MARK: - Modular arithmetic

    func adding(_ other: BigUInt, modulo modulus: BigUInt) -> BigUInt {
        (self + other) % modulus
    }

    func subtracting(_ other: BigUInt, modulo modulus: BigUInt) -> BigUInt {
        let a = self % modulus, b = other % modulus
        return a >= b ? a - b : modulus - (b - a)
    }

    func multiplied(by other: BigUInt, modulo modulus: BigUInt) -> BigUInt {
        (self * other) % modulus
    }

    /// `self^exponent mod modulus` using Montgomery multiplication. `modulus` must be odd.
    func power(_ exponent: BigUInt, modulo modulus: BigUInt) -> BigUInt {
        Montgomery(modulus: modulus).power(self % modulus, exponent)
    }

    // MARK: - Limb helpers

    /// Compares two limb arrays, ignoring trailing zero limbs.
    fileprivate static func compare(_ a: [UInt64], _ b: [UInt64]) -> Int {
        for index in stride(from: max(a.count, b.count) - 1, through: 0, by: -1) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }

    /// `a -= b`, requires `a >= b`.
    fileprivate static func subtract(_ a: inout [UInt64], _ b: [UInt64]) {
        var borrow = false
        for index in 0..<a.count {
            let y = index < b.count ? b[index] : 0
            let (d1, b1) = a[index].subtractingReportingOverflow(y)
            let (d2, b2) = d1.subtractingReportingOverflow(borrow ? 1 : 0)
            a[index] = d2
            borrow = b1 || b2
        }
    }

    private static func shiftLeftOne(_ a: inout [UInt64], carryIn: Bool) {
        var carry: UInt64 = carryIn ? 1 : 0
        for index in 0..<a.count {
            let next = a[index] >> 63
            a[index] = (a[index] << 1) | carry
            carry = next
        }
    }
}

/// Montgomery arithmetic for a fixed odd modulus (CIOS variant).
private struct Montgomery {
    let modulus: [UInt64]
    /// -modulus^-1 mod 2^64
    let inverse: UInt64
    /// R^2 mod modulus with R = 2^(64 * limbCount), used to enter Montgomery form.
    let rSquared: [UInt64]

    init(modulus: BigUInt) {
        precondition(modulus.bit(0), "Montgomery multiplication requires an odd modulus")
        self.modulus = modulus.limbs

        // Newton iteration: each step doubles the number of correct low bits.
        let n0 = modulus.limbs[0]
        var x: UInt64 = 1
        for _ in 0..<6 { x = x &* (2 &- n0 &* x) }
        inverse = 0 &- x

        let r2 = BigUInt(limbs: [UInt64](repeating: 0, count: 2 * modulus.limbs.count) + [1]) % modulus
        rSquared = Self.padded(r2.limbs, to: modulus.limbs.count)
    }

    func power(_ base: BigUInt, _ exponent: BigUInt) -> BigUInt {
        let one = Self.padded([1], to: modulus.count)
        let montBase = multiply(Self.padded(base.limbs, to: modulus.count), rSquared)
        var result = multiply(one, rSquared)
        for index in stride(from: exponent.bitWidth - 1, through: 0, by: -1) {
            result = multiply(result, result)
            if exponent.bit(index) {
                result = multiply(result, montBase)
            }
        }
        return BigUInt(limbs: multiply(result, one))
    }

    /// Returns `a * b * R^-1 mod modulus`. Inputs must be `< modulus` and padded to its limb count.
    func multiply(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        let n = modulus.count
        var t = [UInt64](repeating: 0, count: n + 2)
        for i in 0..<n {
            var carry: UInt64 = 0
            for j in 0..<n {
                let (hi, lo) = a[j].multipliedFullWidth(by: b[i])
                let (s1, c1) = t[j].addingReportingOverflow(lo)
                let (s2, c2) = s1.addingReportingOverflow(carry)
                t[j] = s2
                carry = hi &+ (c1 ? 1 : 0) &+ (c2 ? 1 : 0)
            }
            var (sum, overflow) = t[n].addingReportingOverflow(carry)
            t[n] = sum
            t[n + 1] = overflow ? 1 : 0

            // Add m * modulus so that the lowest limb becomes zero, then shift right by one limb.
            let m = t[0] &* inverse
            let (hi0, lo0) = m.multipliedFullWidth(by: modulus[0])
            carry = hi0 &+ (t[0].addingReportingOverflow(lo0).overflow ? 1 : 0)
            for j in 1..<n {
                let (hi, lo) = m.multipliedFullWidth(by: modulus[j])
                let (s1, c1) = t[j].addingReportingOverflow(lo)
                let (s2, c2) = s1.addingReportingOverflow(carry)
                t[j - 1] = s2
                carry = hi &+ (c1 ? 1 : 0) &+ (c2 ? 1 : 0)
            }
            (sum, overflow) = t[n].addingReportingOverflow(carry)
            t[n - 1] = sum
            t[n] = t[n + 1] &+ (overflow ? 1 : 0)
        }

        var result = Array(t[0...n])
        if BigUInt.compare(result, modulus) >= 0 {
            BigUInt.subtract(&result, modulus)
        }
        return Array(result[0..<n])
    }

    private static func padded(_ limbs: [UInt64], to count: Int) -> [UInt64] {
        limbs + [UInt64](repeating: 0, count: count - limbs.count)
    }
}
