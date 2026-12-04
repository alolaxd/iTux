// SPDX-License-Identifier: GPL-2.0-or-later
import Compression
import CryptoKit
import Foundation

/// Fedora's official ARM64 disk: downloaded from fedoraproject.org, checked, unpacked to a sparse file.
enum FedoraImage {
    static let name = "Fedora 45 Minimal"
    static let url = URL(string: "https://download.fedoraproject.org/pub/fedora/linux/releases/45/Spins/aarch64/images/Fedora-Minimal-45-1.4.aarch64.raw.xz")!
    static let sha256 = "85cd74fc507b42e0bdb3921f9a4396ba231596de49733492d4f4fc86a45d3841"
    static let diskSize: UInt64 = 32 << 30

    enum Failure: LocalizedError {
        case checksum, damaged, write(Int32), http(Int)
        var errorDescription: String? {
            switch self {
            case .checksum: return "The download does not match Fedora's checksum. It was deleted."
            case .damaged: return "The image is damaged."
            case .write(let code): return "Writing the disk failed: \(String(cString: strerror(code)))"
            case .http(let code): return "The download server answered \(code)."
            }
        }
    }

    static func checksum(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let data = try handle.read(upToCount: 4 << 20), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Unpacks `xz` to `raw`, leaving holes for zeros, then grows the disk to `diskSize`.
    static func unpack(_ xz: URL, to raw: URL, progress: (Double) -> Void) throws {
        let part = raw.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: part)
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: part) } }
        let input = try FileHandle(forReadingFrom: xz)
        defer { try? input.close() }
        let total = Double((try? input.seekToEnd()) ?? 1)
        try input.seek(toOffset: 0)
        let fd = open(part.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { throw Failure.write(errno) }
        defer { close(fd) }

        let size = 1 << 20
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { out.deallocate(); stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZMA) == COMPRESSION_STATUS_OK else { throw Failure.damaged }
        defer { compression_stream_destroy(stream) }
        stream.pointee.dst_ptr = out
        stream.pointee.dst_size = size
        var offset: off_t = 0, read = 0.0, finished = false, status = COMPRESSION_STATUS_OK

        func flush() throws {
            let count = size - stream.pointee.dst_size
            if count > 0, !(out[0] == 0 && memcmp(out, out + 1, count - 1) == 0) {
                var done = 0
                while done < count {
                    let n = pwrite(fd, out + done, count - done, offset + off_t(done))
                    guard n > 0 else { throw Failure.write(errno) }
                    done += n
                }
            }
            offset += off_t(count)
            stream.pointee.dst_ptr = out
            stream.pointee.dst_size = size
        }
        while status != COMPRESSION_STATUS_END {
            try autoreleasepool {
                let chunk = try input.read(upToCount: size) ?? Data()
                finished = chunk.isEmpty
                read += Double(chunk.count)
                try chunk.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                    let empty = UnsafePointer(out)
                    stream.pointee.src_ptr = bytes.bindMemory(to: UInt8.self).baseAddress ?? empty
                    stream.pointee.src_size = bytes.count
                    repeat {
                        let before = (stream.pointee.src_size, stream.pointee.dst_size)
                        status = compression_stream_process(stream, finished ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                        guard status != COMPRESSION_STATUS_ERROR else { throw Failure.damaged }
                        if stream.pointee.dst_size == 0 || status == COMPRESSION_STATUS_END { try flush() }
                        else if before == (stream.pointee.src_size, stream.pointee.dst_size) {
                            if finished { throw Failure.damaged }
                            break
                        }
                    } while status != COMPRESSION_STATUS_END && (stream.pointee.src_size > 0 || finished)
                }
            }
            progress(min(1, read / total))
        }
        guard ftruncate(fd, off_t(max(UInt64(offset), diskSize))) == 0 else { throw Failure.write(errno) }
        try? FileManager.default.removeItem(at: raw)
        try FileManager.default.moveItem(at: part, to: raw)
        complete = true
    }
}
