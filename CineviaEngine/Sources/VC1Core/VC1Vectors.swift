/// Vector helpers that the compiler turns into single instructions. The generic operations of the standard library
/// (`truncatingIfNeeded`, `clamped`, comparisons and `replacing`) work lane by lane and cost several times as much.
typealias VC1Row = SIMD8<Int16>
typealias VC1Bytes = SIMD8<UInt8>
typealias VC1Bytes16 = SIMD16<UInt8>

/// Even bytes from `e`, odd bytes from `o`
@inline(__always) func vc1Interleave(_ e: VC1Bytes, _ o: VC1Bytes) -> VC1Bytes16 {
    VC1Bytes16(e[0], o[0], e[1], o[1], e[2], o[2], e[3], o[3], e[4], o[4], e[5], o[5], e[6], o[6], e[7], o[7])
}

@inline(__always) func vc1Widen(_ v: VC1Bytes) -> VC1Row { unsafeBitCast(vc1Interleave(v, .zero), to: VC1Row.self) }

/// The low byte of every lane
@inline(__always) func vc1Narrow(_ v: VC1Row) -> VC1Bytes {
    let b = unsafeBitCast(v, to: VC1Bytes16.self)
    return VC1Bytes(b[0], b[2], b[4], b[6], b[8], b[10], b[12], b[14])
}

/// -1 in lanes below zero, otherwise 0
@inline(__always) func vc1Sign(_ v: VC1Row) -> VC1Row { v &>> 15 }

@inline(__always) func vc1Magnitude(_ v: VC1Row) -> VC1Row {
    let s = vc1Sign(v)
    return (v ^ s) &- s
}

/// The difference must fit into 16 bits.
@inline(__always) func vc1Min(_ a: VC1Row, _ b: VC1Row) -> VC1Row {
    let d = a &- b
    return b &+ (d & vc1Sign(d))
}

/// Limits to 0...255
@inline(__always) func vc1Clamp(_ v: VC1Row) -> VC1Bytes {
    let positive = v & ~vc1Sign(v)
    // Above 255 the sign mask fills the low byte with ones.
    return vc1Narrow(positive | vc1Sign(255 &- positive))
}

@inline(__always) func vc1Load(_ p: UnsafePointer<UInt8>) -> VC1Row { vc1Widen(UnsafeRawPointer(p).loadUnaligned(as: VC1Bytes.self)) }
@inline(__always) func vc1Load(_ p: UnsafeMutablePointer<UInt8>) -> VC1Row { vc1Load(UnsafePointer(p)) }
@inline(__always) func vc1Store(_ v: VC1Bytes, _ p: UnsafeMutablePointer<UInt8>) { UnsafeMutableRawPointer(p).storeBytes(of: v, as: VC1Bytes.self) }
@inline(__always) func vc1Load16(_ p: UnsafePointer<UInt8>) -> VC1Bytes16 { UnsafeRawPointer(p).loadUnaligned(as: VC1Bytes16.self) }
@inline(__always) func vc1Store16(_ v: VC1Bytes16, _ p: UnsafeMutablePointer<UInt8>) { UnsafeMutableRawPointer(p).storeBytes(of: v, as: VC1Bytes16.self) }

/// Even and odd bytes of 16, widened
@inline(__always) func vc1Split(_ v: VC1Bytes16) -> (VC1Row, VC1Row) {
    let w = unsafeBitCast(v, to: SIMD8<UInt16>.self)
    return (unsafeBitCast(w & 0xFF, to: VC1Row.self), unsafeBitCast(w &>> 8, to: VC1Row.self))
}

@inline(__always) func vc1Join(_ even: VC1Row, _ odd: VC1Row) -> VC1Bytes16 { unsafeBitCast(even | odd &<< 8, to: VC1Bytes16.self) }
