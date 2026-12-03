import Foundation
import libzstd

enum BlendCompressionKind: String {
    case uncompressed = "Uncompressed"
    case zstd = "Zstandard (zstd)"
    case gzip = "Gzip (zlib)"
}

enum BlendDecompressorError: LocalizedError {
    case unreadableFile(String)
    case invalidBlendMagic
    case decompressionFailed(String)
    case cacheLimitExceeded(Int)

    var errorDescription: String? {
        switch self {
        case .unreadableFile(let path):
            return "Could not read file at \(path)."
        case .invalidBlendMagic:
            return "This file does not appear to be a valid Blender (.blend) file."
        case .decompressionFailed(let msg):
            return "Failed to decompress .blend stream: \(msg)"
        case .cacheLimitExceeded(let mb):
            return "Decompressed file exceeded the configured \(mb) MB disk stream cache limit."
        }
    }
}

struct PreparedBlendFile {
    let mappedData: Data
    let compression: BlendCompressionKind
    let sourceFileSizeBytes: Int64
    let tempCacheURL: URL?
}

enum BlendDecompressor {
    static var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("BlendStreamCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func currentCacheSizeMB() -> Double {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        let total = items.reduce(Int64(0)) { acc, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return acc + Int64(size)
        }
        return Double(total) / (1024.0 * 1024.0)
    }

    static func clearCache() {
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for item in items {
                try? fm.removeItem(at: item)
            }
        }
    }

    /// Streams `.blend` (raw, zstd, or gzip) into an OS memory-mapped `Data` buffer
    /// so 4 GB RAM iPads never hold the full uncompressed file on the Swift heap.
    static func prepareMappedBlend(at sourceURL: URL, maxCacheMB: Int) throws -> PreparedBlendFile {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let attrs = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        let fileSize = (attrs[.size] as? Int64) ?? 0

        guard let handle = try? FileHandle(forReadingFrom: sourceURL) else {
            throw BlendDecompressorError.unreadableFile(sourceURL.lastPathComponent)
        }
        let headerBytes = (try? handle.read(upToCount: 7)) ?? Data()
        try? handle.close()

        guard headerBytes.count >= 4 else {
            throw BlendDecompressorError.invalidBlendMagic
        }

        // 1. Raw uncompressed BLENDER file -> map directly without duplicating!
        if headerBytes.count >= 7, String(data: headerBytes.prefix(7), encoding: .ascii) == "BLENDER" {
            let mapped = try Data(contentsOf: sourceURL, options: .alwaysMapped)
            return PreparedBlendFile(
                mappedData: mapped,
                compression: .uncompressed,
                sourceFileSizeBytes: fileSize,
                tempCacheURL: nil
            )
        }

        // 2. Zstandard magic: 28 B5 2F FD (Blender 3.0 - 5.0 default compression)
        let bytes = [UInt8](headerBytes)
        let outURL = cacheDirectory.appendingPathComponent("stream_\(UUID().uuidString).blend")
        let maxOutBytes = Int64(max(256, maxCacheMB)) * 1024 * 1024

        if bytes[0] == 0x28 && bytes[1] == 0xB5 && bytes[2] == 0x2F && bytes[3] == 0xFD {
            try streamDecompressZstd(from: sourceURL, to: outURL, maxBytes: maxOutBytes)
            let mapped = try Data(contentsOf: outURL, options: .alwaysMapped)
            guard mapped.count >= 12, String(data: mapped.prefix(7), encoding: .ascii) == "BLENDER" else {
                try? FileManager.default.removeItem(at: outURL)
                throw BlendDecompressorError.invalidBlendMagic
            }
            return PreparedBlendFile(
                mappedData: mapped,
                compression: .zstd,
                sourceFileSizeBytes: fileSize,
                tempCacheURL: outURL
            )
        }

        // 3. Gzip magic: 1F 8B (Blender 2.8 - 2.9x compression)
        if bytes[0] == 0x1F && bytes[1] == 0x8B {
            try streamDecompressGzip(from: sourceURL, to: outURL, maxBytes: maxOutBytes)
            let mapped = try Data(contentsOf: outURL, options: .alwaysMapped)
            guard mapped.count >= 12, String(data: mapped.prefix(7), encoding: .ascii) == "BLENDER" else {
                try? FileManager.default.removeItem(at: outURL)
                throw BlendDecompressorError.invalidBlendMagic
            }
            return PreparedBlendFile(
                mappedData: mapped,
                compression: .gzip,
                sourceFileSizeBytes: fileSize,
                tempCacheURL: outURL
            )
        }

        throw BlendDecompressorError.invalidBlendMagic
    }

    private static func streamDecompressZstd(from srcURL: URL, to dstURL: URL, maxBytes: Int64) throws {
        guard let dstream = ZSTD_createDStream() else {
            throw BlendDecompressorError.decompressionFailed("Unable to allocate ZSTD_DStream")
        }
        defer { ZSTD_freeDStream(dstream) }
        ZSTD_initDStream(dstream)

        let inChunkSize = max(64 * 1024, ZSTD_DStreamInSize())
        let outChunkSize = max(128 * 1024, ZSTD_DStreamOutSize())

        FileManager.default.createFile(atPath: dstURL.path, contents: nil)
        let inHandle = try FileHandle(forReadingFrom: srcURL)
        let outHandle = try FileHandle(forWritingTo: dstURL)
        defer {
            try? inHandle.close()
            try? outHandle.close()
        }

        var outBuffer = [UInt8](repeating: 0, count: outChunkSize)
        var totalWritten: Int64 = 0

        while true {
            let chunk = try inHandle.read(upToCount: inChunkSize) ?? Data()
            if chunk.isEmpty { break }

            try chunk.withUnsafeBytes { rawIn in
                guard let inBase = rawIn.baseAddress else { return }
                var inBuf = ZSTD_inBuffer(src: inBase, size: chunk.count, pos: 0)

                while inBuf.pos < inBuf.size {
                    let result: Int = outBuffer.withUnsafeMutableBytes { rawOut in
                        var outBuf = ZSTD_outBuffer(dst: rawOut.baseAddress, size: outChunkSize, pos: 0)
                        let code = ZSTD_decompressStream(dstream, &outBuf, &inBuf)
                        if ZSTD_isError(code) != 0 {
                            return -1
                        }
                        return outBuf.pos
                    }
                    if result < 0 {
                        throw BlendDecompressorError.decompressionFailed("Corrupted zstd frame")
                    }
                    if result > 0 {
                        totalWritten += Int64(result)
                        if totalWritten > maxBytes {
                            try? FileManager.default.removeItem(at: dstURL)
                            throw BlendDecompressorError.cacheLimitExceeded(Int(maxBytes / (1024 * 1024)))
                        }
                        try outHandle.write(contentsOf: Data(outBuffer[0..<result]))
                    }
                }
            }
        }
    }

    private static func streamDecompressGzip(from srcURL: URL, to dstURL: URL, maxBytes: Int64) throws {
        guard let gz = gzopen(srcURL.path, "rb") else {
            throw BlendDecompressorError.decompressionFailed("gzopen failed")
        }
        defer { gzclose(gz) }

        FileManager.default.createFile(atPath: dstURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: dstURL)
        defer { try? outHandle.close() }

        let chunkSize = 128 * 1024
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var totalWritten: Int64 = 0

        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { raw -> Int32 in
                gzread(gz, raw.baseAddress, UInt32(chunkSize))
            }
            if bytesRead < 0 {
                try? FileManager.default.removeItem(at: dstURL)
                throw BlendDecompressorError.decompressionFailed("gzread failed")
            }
            if bytesRead == 0 { break }

            totalWritten += Int64(bytesRead)
            if totalWritten > maxBytes {
                try? FileManager.default.removeItem(at: dstURL)
                throw BlendDecompressorError.cacheLimitExceeded(Int(maxBytes / (1024 * 1024)))
            }
            try outHandle.write(contentsOf: Data(buffer[0..<Int(bytesRead)]))
        }
    }
}
