import CineviaCore
import Foundation

// Disc images (.img, .iso) via the server's disc core (CineviaCore in the submodule Dependencies/cinevia):
// UDF 1.02-2.50 with metadata partition, otherwise ISO 9660. The core only reads against `RangeReader`; the engine puts
// its `ByteSource` in front (file, HTTP with bearer and pinned key). The core reads the management data (descriptors,
// directories) through its `Cache` in 64 KB blocks; the engine reads the file contents
// itself via the entry's extents, so that large reads do not break up into 64 KB pieces.

/// The engine's `ByteSource` as the core's `RangeReader`
struct CoreReader: RangeReader {
    let source: any ByteSource
    let size: UInt64

    func readInto(_ range: Range<UInt64>) async throws -> [UInt8] {
        guard range.upperBound <= size else { throw ReadError.outside(range, size: size) }
        var out: [UInt8] = []
        out.reserveCapacity(range.count)
        var pos = range.lowerBound
        while pos < range.upperBound {
            let d = try await source.read(at: Int64(pos), count: Int(range.upperBound - pos))
            guard !d.isEmpty else { throw ReadError.shortRead(expected: range.count, preserved: out.count) }
            out.append(contentsOf: d)
            pos += UInt64(d.count)
        }
        return out
    }
}

/// Files of an image as the engine's `FileProvider`. Paths without a leading slash, case-insensitive.
public struct DiscImageFileProvider: CineviaEngine.FileProvider {
    public let filesystem: any Filesystem
    let source: any ByteSource
    private let directories = Directories()

    public static func open(_ source: any ByteSource) async throws -> DiscImageFileProvider {
        guard let n = try await source.length(), n > 0 else { throw CineviaEngine.FileProviderError.notFound("image without length") }
        let fs = try await DiscImage.openFile(Cache(CoreReader(source: source, size: UInt64(n))))
        return DiscImageFileProvider(filesystem: fs, source: source)
    }

    public var description: String { "\(filesystem.kind.rawValue.uppercased()) \(filesystem.label) in \(source.description)" }

    /// Entry for a path, `nil` if it does not exist
    public func entry(_ path: String) async throws -> DiscImageItem? {
        var current = filesystem.root
        for part in path.split(separator: "/") where !part.isEmpty {
            guard current.isDirectory else { return nil }
            let t = String(part)
            let children = try await children(current)
            guard let k = children.first(where: { $0.name == t }) ?? children.first(where: { $0.name.lowercased() == t.lowercased() })
            else { return nil }
            current = k
        }
        return current
    }

    /// Contents of a directory (cached)
    public func children(_ dir: DiscImageItem) async throws -> [DiscImageItem] {
        if let k = await directories.get(dir) { return k }
        let k = try await filesystem.content(from: dir)
        await directories.set(dir, k)
        return k
    }

    public func source(_ path: String) throws -> any ByteSource { LazyDiscImageFile(provider: self, path: path) }

    public func list(_ directory: String) async throws -> [String] {
        guard let d = try await entry(directory), d.isDirectory else { throw CineviaEngine.FileProviderError.notFound(directory) }
        return try await children(d).map(\.name).sorted()
    }

    public func contents(of path: String) async throws -> Data? {
        guard let e = try await entry(path), !e.isDirectory else { return nil }
        guard e.size <= UInt64(Self.contentsLimit) else { throw CineviaEngine.FileProviderError.tooLarge(path, Int(clamping: e.size)) }
        return try await DiscImageFile(source: source, item: e).read(at: 0, count: Int(e.size))
    }

    /// File as a source, entry resolved immediately
    public func fileSource(_ path: String) async throws -> DiscImageFile {
        guard let e = try await entry(path), !e.isDirectory else { throw CineviaEngine.FileProviderError.notFound(path) }
        return DiscImageFile(source: source, item: e)
    }
}

private actor Directories {
    private var cache: [DiscImageItem: [DiscImageItem]] = [:]
    func get(_ d: DiscImageItem) -> [DiscImageItem]? { cache[d] }
    func set(_ d: DiscImageItem, _ k: [DiscImageItem]) { cache[d] = k }
}

/// A file in the image: reads go via the extents directly to the image's source, gaps are zeros.
public struct DiscImageFile: ByteSource {
    let source: any ByteSource
    public let item: DiscImageItem

    public func length() async throws -> Int64? { Int64(clamping: item.size) }
    public var description: String { "\(item.name) in image \(source.description)" }
    public var isRemote: Bool { source.isRemote }
    /// Extents in the file system before merging (diagnostics)
    public var extentCount: Int { item.extents }

    public func read(at offset: Int64, count: Int) async throws -> Data {
        // Sizes and positions come from the directory of the image, which can be damaged
        let size = Int64(clamping: item.size)
        guard offset >= 0, offset < size, count > 0 else { return Data() }
        let end = offset + min(size - offset, Int64(count))
        var out = Data()
        out.reserveCapacity(Int(min(end - offset, 64 << 20)))
        var filePos: Int64 = 0
        for a in item.sections {
            guard let aEnd = FileNumbers.position(filePos, plus: UInt64(a.length)) else { throw ByteSourceError.readFailed(EIO) }
            defer { filePos = aEnd }
            if aEnd <= offset { continue }
            if filePos >= end { break }
            let from = max(offset, filePos), to = min(end, aEnd)
            if let p = a.position {
                guard var pos = FileNumbers.position(from - filePos, plus: UInt64(p)) else { throw ByteSourceError.readFailed(EIO) }
                var left = Int(to - from)
                while left > 0 {
                    let d = try await source.read(at: pos, count: left)
                    guard !d.isEmpty else { throw ByteSourceError.readFailed(0) }
                    out.append(d)
                    pos += Int64(d.count); left -= d.count
                }
            } else {
                out.append(Data(count: Int(to - from)))
            }
        }
        return out
    }
}

/// `source(_:)` is synchronous; the entry is resolved on first access.
final class LazyDiscImageFile: ByteSource, @unchecked Sendable {
    let provider: DiscImageFileProvider
    let path: String
    private let lock = NSLock()
    private var resolved: DiscImageFile?

    init(provider: DiscImageFileProvider, path: String) { self.provider = provider; self.path = path }

    var description: String { "\(path) in image \(provider.source.description)" }
    var isRemote: Bool { provider.source.isRemote }

    private func file() async throws -> DiscImageFile {
        if let r = lock.withLock({ resolved }) { return r }
        let r = try await provider.fileSource(path)
        lock.withLock { resolved = r }
        return r
    }

    func length() async throws -> Int64? { try await file().length() }
    func read(at offset: Int64, count: Int) async throws -> Data { try await file().read(at: offset, count: count) }
}
