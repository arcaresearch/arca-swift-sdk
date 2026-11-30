import Foundation

/// A typed-data value that does not fit its EIP-712 type.
public struct TypedDataError: Error, CustomStringConvertible, Sendable {
    public let description: String
    init(_ description: String) { self.description = description }
}

/// EIP-712 hashing of any typed-data document, as `eth_signTypedData_v4`
/// computes it.
public enum TypedData {
    /// The signing hash, keccak256(0x1901 ‖ domainSeparator ‖
    /// hashStruct(primaryType, message)), as 0x-prefixed hex. `json` is the
    /// document (`types`, `primaryType`, `domain`, `message`). The domain is
    /// hashed with the fields `types.EIP712Domain` lists, so a `salt` domain
    /// is supported. Throws on a value that does not fit its type.
    public static func hash(_ json: Data) throws -> String {
        guard let doc = try JSONSerialization.jsonObject(with: json) as? [String: Any] else { throw TypedDataError("eip712: not an object") }
        return try hash(document: doc)
    }

    /// The signing hash of an already decoded document (JSONSerialization).
    public static func hash(document doc: [String: Any]) throws -> String {
        guard let raw = doc["types"] as? [String: Any], let primary = doc["primaryType"] as? String else { throw TypedDataError("eip712: no types or primaryType") }
        var types: [String: [(name: String, type: String)]] = [:]
        for (name, fields) in raw {
            guard let list = fields as? [[String: Any]] else { throw TypedDataError("eip712: \(name) is not a field list") }
            types[name] = try list.map {
                guard let n = $0["name"] as? String, let t = $0["type"] as? String else { throw TypedDataError("eip712: \(name) has a bad field") }
                return (n, t)
            }
        }
        guard types["EIP712Domain"] != nil, types[primary] != nil else { throw TypedDataError("eip712: the document names no EIP712Domain or primary type") }
        let domain = try hashStruct(types, "EIP712Domain", doc["domain"] as Any)
        let message = try hashStruct(types, primary, doc["message"] as Any)
        return "0x" + hex(Keccak256.digest([0x19, 0x01] + domain + message))
    }

    static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    static func bytes(fromHex s: String) -> [UInt8]? {
        var h = s.hasPrefix("0x") || s.hasPrefix("0X") ? String(s.dropFirst(2)) : s
        if h.count % 2 == 1 { h = "0" + h }
        var out: [UInt8] = []
        out.reserveCapacity(h.count / 2)
        var i = h.startIndex
        while i < h.endIndex {
            let j = h.index(i, offsetBy: 2)
            guard let b = UInt8(h[i..<j], radix: 16) else { return nil }
            out.append(b)
            i = j
        }
        return out
    }

    private static func baseType(_ t: String) -> String {
        var t = t
        while t.hasSuffix("]"), let open = t.lastIndex(of: "[") { t = String(t[..<open]) }
        return t
    }

    private static func dependencies(_ types: [String: [(name: String, type: String)]], _ t: String, _ found: inout Set<String>) {
        let base = baseType(t)
        guard !found.contains(base), let fields = types[base] else { return }
        found.insert(base)
        for f in fields { dependencies(types, f.type, &found) }
    }

    private static func encodeType(_ types: [String: [(name: String, type: String)]], _ primary: String) -> String {
        var found = Set<String>()
        dependencies(types, primary, &found)
        found.remove(primary)
        return ([primary] + found.sorted()).map { t in
            "\(t)(" + (types[t] ?? []).map { "\($0.type) \($0.name)" }.joined(separator: ",") + ")"
        }.joined()
    }

    private static func hashStruct(_ types: [String: [(name: String, type: String)]], _ t: String, _ value: Any) throws -> [UInt8] {
        guard let obj = value as? [String: Any] else { throw TypedDataError("eip712: \(t) needs an object") }
        var enc = Keccak256.digest(encodeType(types, t))
        for f in types[t] ?? [] {
            guard let v = obj[f.name] else { throw TypedDataError("eip712: \(t).\(f.name) is missing") }
            enc += try encodeValue(types, f.type, v)
        }
        return Keccak256.digest(enc)
    }

    private static func isBool(_ v: Any) -> Bool? {
        if let b = v as? Bool, let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return b }
        return nil
    }

    /// A 32-byte big-endian word for an integer of `bits` (two's complement
    /// when signed), from a decimal or 0x string or a JSON number.
    static func integerWord(_ value: Any, bits: Int, signed: Bool) throws -> [UInt8] {
        var s: String
        if let str = value as? String { s = str }
        else if let n = value as? NSNumber, isBool(n) == nil, let i = Int64(exactly: n.doubleValue) { s = String(i) }
        else { throw TypedDataError("eip712: \(value) is not an integer") }
        let negative = s.hasPrefix("-")
        if negative { s.removeFirst() }
        var mag = [UInt8](repeating: 0, count: 33)
        if s.hasPrefix("0x") {
            guard s.count > 2, let b = bytes(fromHex: String(s.dropFirst(2))), b.count <= 33 else { throw TypedDataError("eip712: \(value) is not an integer") }
            mag.replaceSubrange((33 - b.count)..., with: b)
        } else {
            guard !s.isEmpty, s.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw TypedDataError("eip712: \(value) is not an integer") }
            for c in s.utf8 {
                var carry = Int(c - 48)
                for i in stride(from: 32, through: 0, by: -1) {
                    let x = Int(mag[i]) * 10 + carry
                    mag[i] = UInt8(x & 0xff)
                    carry = x >> 8
                }
                if carry != 0 { throw TypedDataError("eip712: \(value) is out of range") }
            }
        }
        // Magnitude limit: < 2^bits unsigned, < 2^(bits-1) signed (== for the minimum).
        let limitBits = signed ? bits - 1 : bits
        let isZero = mag.allSatisfy { $0 == 0 }
        func fits(_ m: [UInt8], _ k: Int) -> Bool {
            let totalBits = 33 * 8
            for (i, byte) in m.enumerated() where byte != 0 {
                let highest = (totalBits - i * 8) - byte.leadingZeroBitCount
                return highest <= k
            }
            return true
        }
        var ok = fits(mag, limitBits)
        if signed && negative && !ok {
            // -2^(bits-1) is allowed.
            var boundary = [UInt8](repeating: 0, count: 33)
            let bit = bits - 1
            boundary[32 - bit / 8] = UInt8(1 << (bit % 8))
            ok = mag == boundary
        }
        guard ok, signed || !negative || isZero else { throw TypedDataError("eip712: \(value) is out of range for \(signed ? "int" : "uint")\(bits)") }
        var word = Array(mag[1...])
        if negative && !isZero {
            word = word.map { ~$0 }
            for i in stride(from: 31, through: 0, by: -1) {
                let (sum, overflow) = word[i].addingReportingOverflow(1)
                word[i] = sum
                if !overflow { break }
            }
        }
        return word
    }

    private static func encodeValue(_ types: [String: [(name: String, type: String)]], _ t: String, _ value: Any) throws -> [UInt8] {
        if t.hasSuffix("]"), let open = t.lastIndex(of: "[") {
            let inner = String(t[..<open])
            let count = String(t[t.index(after: open)..<t.index(before: t.endIndex)])
            guard let items = value as? [Any] else { throw TypedDataError("eip712: \(t) needs an array") }
            if !count.isEmpty, Int(count) != items.count { throw TypedDataError("eip712: \(t) needs \(count) items") }
            return Keccak256.digest(try items.flatMap { try encodeValue(types, inner, $0) })
        }
        if types[t] != nil { return try hashStruct(types, t, value) }
        switch t {
        case "string":
            guard let s = value as? String else { throw TypedDataError("eip712: string needs a string") }
            return Keccak256.digest(s)
        case "bytes":
            guard let s = value as? String, let b = bytes(fromHex: s) else { throw TypedDataError("eip712: bytes needs hex") }
            return Keccak256.digest(b)
        case "bool":
            guard let b = isBool(value) else { throw TypedDataError("eip712: bool needs true or false") }
            return [UInt8](repeating: 0, count: 31) + [b ? 1 : 0]
        case "address":
            guard let s = value as? String, s.count == 42, s.hasPrefix("0x"), let b = bytes(fromHex: s), b.count == 20 else { throw TypedDataError("eip712: \(value) is not an address") }
            return [UInt8](repeating: 0, count: 12) + b
        default:
            break
        }
        if t.hasPrefix("uint") || t.hasPrefix("int") {
            let signed = t.hasPrefix("int")
            let digits = t.dropFirst(signed ? 3 : 4)
            guard let bits = digits.isEmpty ? 256 : Int(digits), bits > 0, bits <= 256, bits % 8 == 0 else { throw TypedDataError("eip712: unknown type \(t)") }
            return try integerWord(value, bits: bits, signed: signed)
        }
        if t.hasPrefix("bytes"), let n = Int(t.dropFirst(5)), n >= 1, n <= 32 {
            guard let s = value as? String, s.hasPrefix("0x"), let b = bytes(fromHex: s), b.count == n else { throw TypedDataError("eip712: \(value) is not \(t)") }
            return b + [UInt8](repeating: 0, count: 32 - n)
        }
        throw TypedDataError("eip712: unknown type \(t)")
    }
}
