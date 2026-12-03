import Foundation

/// Represents a single parsed file block (`BHead`) inside a `.blend` file.
struct BlendBlock {
    let code: String
    let dataOffset: Int
    let size: Int
    let oldPointer: UInt64
    let sdnaIndex: Int
    let count: Int
}

struct DNAField {
    let rawName: String
    let cleanName: String
    let typeName: String
    let offset: Int
    let size: Int
    let isPointer: Bool
    let arrayElements: Int
}

struct DNAStruct {
    let name: String
    let size: Int
    let fields: [DNAField]
    let fieldsByName: [String: DNAField]
}

enum BlendSDNAError: LocalizedError {
    case invalidHeader
    case missingDNA1Block
    case malformedDNA1

    var errorDescription: String? {
        switch self {
        case .invalidHeader: return "Unrecognized .blend binary header."
        case .missingDNA1Block: return "Missing DNA1 schema block inside .blend file."
        case .malformedDNA1: return "Could not decode DNA1 structure table."
        }
    }
}

/// Zero-copy binary `.blend` header, `BHead` block index, and `DNA1` SDNA schema parser.
/// Supports Blender 2.80 through 5.0 (both 12-byte standard and 17-byte large-file headers).
final class BlendFileReader {
    let data: Data
    let pointerSize: Int
    let isLittleEndian: Bool
    let blenderVersion: String
    let isLargeFormat50: Bool

    let blocks: [BlendBlock]
    let blocksByPointer: [UInt64: BlendBlock]
    let blocksByCode: [String: [BlendBlock]]

    let structsByIndex: [DNAStruct]
    let structsByName: [String: DNAStruct]

    init(data: Data) throws {
        self.data = data
        guard data.count >= 16 else { throw BlendSDNAError.invalidHeader }

        // Parse header:
        // Standard (<= 4.x): "BLENDER" (7) + ('_'|'-') (1) + ('v'|'V') (1) + "403" (3) = 12 bytes
        // Blender 5.0 Large: "BLENDER" (7) + "17" (2) + '-' (1) + "01" (2) + ('v'|'V') (1) + "0500" (4) = 17 bytes
        let magic = String(data: data[0..<7], encoding: .ascii)
        guard magic == "BLENDER" else { throw BlendSDNAError.invalidHeader }

        let b7 = data[7]
        let cursorStart: Int
        if b7 == UInt8(ascii: "_") || b7 == UInt8(ascii: "-") {
            self.isLargeFormat50 = false
            self.pointerSize = (b7 == UInt8(ascii: "-")) ? 8 : 4
            self.isLittleEndian = (data[8] == UInt8(ascii: "v"))
            let vStr = String(data: data[9..<12], encoding: .ascii) ?? "400"
            if vStr.count == 3 {
                self.blenderVersion = "\(vStr.prefix(1)).\(Int(vStr.suffix(2)) ?? 0)"
            } else {
                self.blenderVersion = vStr
            }
            cursorStart = 12
        } else {
            // Blender 5.0+ large header ("BLENDER17-01v0500")
            guard data.count >= 17 else { throw BlendSDNAError.invalidHeader }
            let headerSizeStr = String(data: data[7..<9], encoding: .ascii) ?? "17"
            let headerSize = Int(headerSizeStr) ?? 17
            self.isLargeFormat50 = true
            self.pointerSize = (data[9] == UInt8(ascii: "-")) ? 8 : 4
            self.isLittleEndian = (data[12] == UInt8(ascii: "v"))
            let vStr = String(data: data[13..<17], encoding: .ascii) ?? "0500"
            let major = Int(vStr.prefix(2)) ?? 5
            let minor = Int(vStr.suffix(2)) ?? 0
            self.blenderVersion = "\(major).\(minor)"
            cursorStart = headerSize
        }

        // Scan BHead blocks
        var parsedBlocks: [BlendBlock] = []
        var byPtr: [UInt64: BlendBlock] = [:]
        var byCode: [String: [BlendBlock]] = [:]
        var dnaBlock: BlendBlock?

        var cursor = cursorStart
        let headerLen = isLargeFormat50 ? 48 : (16 + pointerSize) // 24 for 64-bit, 20 for 32-bit, 48 for 5.0

        while cursor + headerLen <= data.count {
            let code = Self.readCode4(data: data, offset: cursor)
            if code == "ENDB" { break }

            let size: Int
            let oldPtr: UInt64
            let sdnaIdx: Int
            let count: Int

            if isLargeFormat50 {
                // BHeadLarge (48 bytes):
                // 0..4 code, 4..8 sdna_index, 8..16 old_ptr, 16..24 len, 24..32 nr
                sdnaIdx = Int(Self.readI32(data: data, offset: cursor + 4, le: isLittleEndian))
                oldPtr  = Self.readU64(data: data, offset: cursor + 8, le: isLittleEndian)
                size    = Int(Self.readI64(data: data, offset: cursor + 16, le: isLittleEndian))
                count   = Int(Self.readI64(data: data, offset: cursor + 24, le: isLittleEndian))
            } else if pointerSize == 8 {
                // BHead8 (24 bytes): 0..4 code, 4..8 len, 8..16 old, 16..20 SDNAnr, 20..24 nr
                size    = Int(Self.readI32(data: data, offset: cursor + 4, le: isLittleEndian))
                oldPtr  = Self.readU64(data: data, offset: cursor + 8, le: isLittleEndian)
                sdnaIdx = Int(Self.readI32(data: data, offset: cursor + 16, le: isLittleEndian))
                count   = Int(Self.readI32(data: data, offset: cursor + 20, le: isLittleEndian))
            } else {
                // BHead4 (20 bytes): 0..4 code, 4..8 len, 8..12 old, 12..16 SDNAnr, 16..20 nr
                size    = Int(Self.readI32(data: data, offset: cursor + 4, le: isLittleEndian))
                oldPtr  = UInt64(Self.readU32(data: data, offset: cursor + 8, le: isLittleEndian))
                sdnaIdx = Int(Self.readI32(data: data, offset: cursor + 12, le: isLittleEndian))
                count   = Int(Self.readI32(data: data, offset: cursor + 16, le: isLittleEndian))
            }

            let payloadOffset = cursor + headerLen
            guard size >= 0, payloadOffset + size <= data.count else { break }

            let block = BlendBlock(
                code: code,
                dataOffset: payloadOffset,
                size: size,
                oldPointer: oldPtr,
                sdnaIndex: sdnaIdx,
                count: max(1, count)
            )
            parsedBlocks.append(block)
            if oldPtr != 0 {
                byPtr[oldPtr] = block
            }
            byCode[code, default: []].append(block)
            if code == "DNA1" {
                dnaBlock = block
            }

            cursor = payloadOffset + size
        }

        self.blocks = parsedBlocks
        self.blocksByPointer = byPtr
        self.blocksByCode = byCode

        guard let dna = dnaBlock else { throw BlendSDNAError.missingDNA1Block }
        let (structsList, structsMap) = try Self.parseDNA1(
            data: data,
            block: dna,
            pointerSize: pointerSize,
            le: isLittleEndian
        )
        self.structsByIndex = structsList
        self.structsByName = structsMap
    }

    // MARK: - DNA1 Parser

    private static func parseDNA1(
        data: Data,
        block: BlendBlock,
        pointerSize: Int,
        le: Bool
    ) throws -> ([DNAStruct], [String: DNAStruct]) {
        let base0 = block.dataOffset
        var pos = base0
        let end = base0 + block.size

        func align4(_ p: inout Int) {
            p = base0 + (((p - base0) + 3) & ~3)
        }

        func readNullTerminatedStrings(count: Int) -> [String] {
            var out: [String] = []
            out.reserveCapacity(count)
            for _ in 0..<count {
                let start = pos
                while pos < end && data[pos] != 0 { pos += 1 }
                let str = String(data: data[start..<pos], encoding: .utf8) ?? ""
                out.append(str)
                if pos < end { pos += 1 } // skip NUL
            }
            return out
        }

        guard pos + 8 <= end, readCode4(data: data, offset: pos) == "SDNA" else {
            throw BlendSDNAError.malformedDNA1
        }
        pos += 4

        // NAME
        guard pos + 8 <= end, readCode4(data: data, offset: pos) == "NAME" else {
            throw BlendSDNAError.malformedDNA1
        }
        pos += 4
        let nameCount = Int(readI32(data: data, offset: pos, le: le))
        pos += 4
        let names = readNullTerminatedStrings(count: nameCount)
        align4(&pos)

        // TYPE
        guard pos + 8 <= end, readCode4(data: data, offset: pos) == "TYPE" else {
            throw BlendSDNAError.malformedDNA1
        }
        pos += 4
        let typeCount = Int(readI32(data: data, offset: pos, le: le))
        pos += 4
        let types = readNullTerminatedStrings(count: typeCount)
        align4(&pos)

        // TLEN
        guard pos + 8 <= end, readCode4(data: data, offset: pos) == "TLEN" else {
            throw BlendSDNAError.malformedDNA1
        }
        pos += 4
        var typeLengths: [Int] = []
        typeLengths.reserveCapacity(typeCount)
        for _ in 0..<typeCount {
            guard pos + 2 <= end else { break }
            typeLengths.append(Int(readU16(data: data, offset: pos, le: le)))
            pos += 2
        }
        align4(&pos)

        // STRC
        guard pos + 8 <= end, readCode4(data: data, offset: pos) == "STRC" else {
            throw BlendSDNAError.malformedDNA1
        }
        pos += 4
        let structCount = Int(readI32(data: data, offset: pos, le: le))
        pos += 4

        var structs: [DNAStruct] = []
        structs.reserveCapacity(structCount)
        var byName: [String: DNAStruct] = [:]

        for _ in 0..<structCount {
            guard pos + 4 <= end else { break }
            let typeIdx = Int(readU16(data: data, offset: pos, le: le))
            let fieldCount = Int(readU16(data: data, offset: pos + 2, le: le))
            pos += 4

            let structName = typeIdx < types.count ? types[typeIdx] : "Unknown_\(typeIdx)"
            let structSize = typeIdx < typeLengths.count ? typeLengths[typeIdx] : 0

            var fields: [DNAField] = []
            fields.reserveCapacity(fieldCount)
            var fieldMap: [String: DNAField] = [:]
            var fieldOffset = 0

            for _ in 0..<fieldCount {
                guard pos + 4 <= end else { break }
                let fTypeIdx = Int(readU16(data: data, offset: pos, le: le))
                let fNameIdx = Int(readU16(data: data, offset: pos + 2, le: le))
                pos += 4

                let fTypeName = fTypeIdx < types.count ? types[fTypeIdx] : "void"
                let fTypeLen  = fTypeIdx < typeLengths.count ? typeLengths[fTypeIdx] : 0
                let rawName   = fNameIdx < names.count ? names[fNameIdx] : ""

                let parsed = parseFieldDeclarator(rawName)
                let elemSize = parsed.isPointer ? pointerSize : fTypeLen
                let totalSize = elemSize * parsed.arrayElements

                let field = DNAField(
                    rawName: rawName,
                    cleanName: parsed.cleanName,
                    typeName: fTypeName,
                    offset: fieldOffset,
                    size: totalSize,
                    isPointer: parsed.isPointer,
                    arrayElements: parsed.arrayElements
                )
                fields.append(field)
                fieldMap[parsed.cleanName] = field
                fieldOffset += totalSize
            }

            let dnaStruct = DNAStruct(
                name: structName,
                size: max(structSize, fieldOffset),
                fields: fields,
                fieldsByName: fieldMap
            )
            structs.append(dnaStruct)
            byName[structName] = dnaStruct
        }

        return (structs, byName)
    }

    private static func parseFieldDeclarator(_ raw: String) -> (cleanName: String, isPointer: Bool, arrayElements: Int) {
        let isPtr = raw.contains("*") || raw.contains("(")
        var elements = 1

        // Parse array dimensions like "obmat[4][4]" -> 16
        var idx = raw.startIndex
        while let open = raw[idx...].firstIndex(of: "["),
              let close = raw[open...].firstIndex(of: "]") {
            let numStr = raw[raw.index(after: open)..<close]
            if let dim = Int(numStr), dim > 0 {
                elements *= dim
            }
            idx = raw.index(after: close)
        }

        // Clean field name: strip '*', '(', ')', and '[...]'
        var clean = raw
        if let bracket = clean.firstIndex(of: "[") {
            clean = String(clean[..<bracket])
        }
        clean = clean.replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .trimmingCharacters(in: .whitespaces)

        return (clean, isPtr, elements)
    }

    // MARK: - Struct-Aware Field Readers

    func dnaStruct(for block: BlendBlock) -> DNAStruct? {
        guard block.sdnaIndex >= 0 && block.sdnaIndex < structsByIndex.count else { return nil }
        return structsByIndex[block.sdnaIndex]
    }

    func fieldOffset(in structName: String, path: [String]) -> (offset: Int, field: DNAField)? {
        guard var currentStruct = structsByName[structName] else { return nil }
        var totalOffset = 0
        for (i, part) in path.enumerated() {
            guard let field = currentStruct.fieldsByName[part] else { return nil }
            totalOffset += field.offset
            if i == path.count - 1 {
                return (totalOffset, field)
            }
            guard !field.isPointer, let nextStruct = structsByName[field.typeName] else { return nil }
            currentStruct = nextStruct
        }
        return nil
    }

    func readPointer(base: Int, structName: String, path: [String]) -> UInt64 {
        guard let info = fieldOffset(in: structName, path: path) else { return 0 }
        let off = base + info.offset
        if pointerSize == 8 {
            return Self.readU64(data: data, offset: off, le: isLittleEndian)
        } else {
            return UInt64(Self.readU32(data: data, offset: off, le: isLittleEndian))
        }
    }

    func readInt32(base: Int, structName: String, path: [String]) -> Int32? {
        guard let info = fieldOffset(in: structName, path: path) else { return nil }
        return Self.readI32(data: data, offset: base + info.offset, le: isLittleEndian)
    }

    func readInt16(base: Int, structName: String, path: [String]) -> Int16? {
        guard let info = fieldOffset(in: structName, path: path) else { return nil }
        return Int16(bitPattern: Self.readU16(data: data, offset: base + info.offset, le: isLittleEndian))
    }

    func readUInt8(base: Int, structName: String, path: [String]) -> UInt8? {
        guard let info = fieldOffset(in: structName, path: path) else { return nil }
        let off = base + info.offset
        guard off >= 0 && off < data.count else { return nil }
        return data[off]
    }

    func readFloat(base: Int, structName: String, path: [String]) -> Float? {
        guard let info = fieldOffset(in: structName, path: path) else { return nil }
        return Self.readF32(data: data, offset: base + info.offset, le: isLittleEndian)
    }

    func readFloatArray(base: Int, structName: String, path: [String], count: Int) -> [Float]? {
        guard let info = fieldOffset(in: structName, path: path) else { return nil }
        let off = base + info.offset
        guard off >= 0 && off + count * 4 <= data.count else { return nil }
        var out: [Float] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            out.append(Self.readF32(data: data, offset: off + i * 4, le: isLittleEndian))
        }
        return out
    }

    func readCString(base: Int, structName: String, path: [String]) -> String? {
        guard let info = fieldOffset(in: structName, path: path) else { return nil }
        let off = base + info.offset
        let maxLen = min(info.field.size, data.count - off)
        guard off >= 0 && maxLen > 0 else { return nil }
        var len = 0
        while len < maxLen && data[off + len] != 0 { len += 1 }
        return String(data: data[off..<(off + len)], encoding: .utf8)
    }

    // MARK: - Low-Level Primitive Readers

    static func readCode4(data: Data, offset: Int) -> String {
        guard offset >= 0 && offset + 4 <= data.count else { return "" }
        var bytes: [UInt8] = []
        for i in 0..<4 {
            let b = data[offset + i]
            if b == 0 { break }
            bytes.append(b)
        }
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }

    static func readU16(data: Data, offset: Int, le: Bool) -> UInt16 {
        guard offset >= 0 && offset + 2 <= data.count else { return 0 }
        let b0 = UInt16(data[offset])
        let b1 = UInt16(data[offset + 1])
        return le ? (b0 | (b1 << 8)) : ((b0 << 8) | b1)
    }

    static func readU32(data: Data, offset: Int, le: Bool) -> UInt32 {
        guard offset >= 0 && offset + 4 <= data.count else { return 0 }
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1])
        let b2 = UInt32(data[offset + 2])
        let b3 = UInt32(data[offset + 3])
        return le
            ? (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
            : ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
    }

    static func readI32(data: Data, offset: Int, le: Bool) -> Int32 {
        Int32(bitPattern: readU32(data: data, offset: offset, le: le))
    }

    static func readU64(data: Data, offset: Int, le: Bool) -> UInt64 {
        guard offset >= 0 && offset + 8 <= data.count else { return 0 }
        let lo = UInt64(readU32(data: data, offset: offset, le: le))
        let hi = UInt64(readU32(data: data, offset: offset + 4, le: le))
        return le ? (lo | (hi << 32)) : ((lo << 32) | hi)
    }

    static func readI64(data: Data, offset: Int, le: Bool) -> Int64 {
        Int64(bitPattern: readU64(data: data, offset: offset, le: le))
    }

    static func readF32(data: Data, offset: Int, le: Bool) -> Float {
        Float(bitPattern: readU32(data: data, offset: offset, le: le))
    }
}
