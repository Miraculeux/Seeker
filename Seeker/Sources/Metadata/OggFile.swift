import Foundation

struct OggFile {
    enum ReadError: LocalizedError {
        case unsupportedCodec

        var errorDescription: String? { localized("No Ogg Vorbis or Opus stream found.") }
    }

    let metadata: MediaMetadata
    let techInfo: MediaTechnicalInfo

    static func read(_ url: URL) throws -> OggFile {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let (head, tags, serial, multiplexed) = try headers(file)
        var tech = MediaTechnicalInfo(container: "Ogg")
        let preSkip: UInt16
        let prefix: String
        if head.starts(with: "\u{1}vorbis".utf8), head.count >= 30 {
            tech.codec = "Vorbis"
            tech.channels = Int(head[11])
            tech.sampleRate = Double(head.littleEndian(at: 12, as: UInt32.self))
            preSkip = 0
            prefix = "\u{3}vorbis"
        } else if head.starts(with: "OpusHead".utf8), head.count >= 19 {
            tech.codec = "Opus"
            tech.channels = Int(head[9])
            // Opus granules always use 48 kHz, regardless of the original input rate.
            tech.sampleRate = 48_000
            preSkip = head.littleEndian(at: 10, as: UInt16.self)
            prefix = "OpusTags"
        } else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard let rate = tech.sampleRate, rate > 0, tech.channels != 0,
              tags.starts(with: prefix.utf8) else { throw CocoaError(.fileReadCorruptFile) }
        let comment = try VorbisComment.decode(tags.dropFirst(prefix.utf8.count))
        try Task.checkCancellation()
        let size = try file.seekToEnd()
        tech.fileSizeBytes = Int64(exactly: size)
        if let end = try finalGranule(file, size: size, serial: serial), end.samples > preSkip {
            let duration = Double(end.samples - UInt64(preSkip)) / rate
            if duration < Double(Int.max) { tech.durationSeconds = duration }
            if !multiplexed && end.isLast {
                tech = TechnicalInfoService.finalize(tech)
            }
        }
        return OggFile(metadata: metadata(from: comment), techInfo: tech)
    }

    private static func metadata(from comment: VorbisComment) -> MediaMetadata {
        var result = MediaMetadata(vendor: comment.vendor)
        var frontCover = false
        var legacyCover: String?
        var legacyMime: String?
        for (key, value) in comment.entries {
            switch key {
            case "METADATA_BLOCK_PICTURE":
                guard !frontCover, let bytes = Data(base64Encoded: value, options: .ignoreUnknownCharacters),
                      let picture = try? FlacPicture.decode(bytes), picture.mimeType != "-->",
                      !picture.data.isEmpty, result.coverArt == nil || picture.pictureType == 3 else { continue }
                result.coverArt = picture.data
                result.coverMimeType = picture.mimeType
                frontCover = picture.pictureType == 3
            case "COVERART": legacyCover = value
            case "COVERARTMIME": legacyMime = value
            default: result.tags.append(.init(key: key, value: value))
            }
        }
        if result.coverArt == nil, let legacyCover,
           let data = Data(base64Encoded: legacyCover, options: .ignoreUnknownCharacters), !data.isEmpty {
            result.coverArt = data
            result.coverMimeType = legacyMime
        }
        return result
    }

    private static func headers(_ file: FileHandle) throws -> (Data, Data, UInt32, Bool) {
        func read(_ count: Int) throws -> Data {
            guard count > 0 else { return Data() }
            guard let bytes = try file.read(upToCount: count), bytes.count == count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return bytes
        }

        var serial: UInt32?
        var multiplexed = false
        var nextSequence: UInt32?
        var head: Data?
        var packet = Data()
        // A large cover may span many pages. Bound the scan even for missing packet terminators.
        while try file.offset() < 32 * 1024 * 1024 {
            try Task.checkCancellation()
            let page = try read(27)
            guard page.starts(with: "OggS\0".utf8) else { throw CocoaError(.fileReadCorruptFile) }
            let id = page.littleEndian(at: 14, as: UInt32.self)
            let lengths = try read(Int(page[26]))
            let body = try read(lengths.reduce(0) { $0 + Int($1) })
            // Skeleton and other logical streams can precede the audio identification page.
            if serial == nil {
                guard page[5] & 2 != 0 else { throw ReadError.unsupportedCodec }
                guard body.starts(with: "\u{1}vorbis".utf8) || body.starts(with: "OpusHead".utf8) else {
                    multiplexed = true
                    continue
                }
                serial = id
            }
            guard id == serial else {
                multiplexed = true
                continue
            }
            let sequence = page.littleEndian(at: 18, as: UInt32.self)
            guard nextSequence == nil || sequence == nextSequence,
                  (page[5] & 1 != 0) == !packet.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            nextSequence = sequence &+ 1
            var offset = 0
            for length in lengths {
                let next = offset + Int(length)
                packet.append(body[offset..<next])
                offset = next
                if length < 255 {
                    if let head { return (head, packet, id, multiplexed) }
                    head = packet
                    packet = Data()
                }
            }
        }
        throw CocoaError(.fileReadTooLarge)
    }

    private static func finalGranule(_ file: FileHandle, size: UInt64, serial: UInt32) throws
        -> (samples: UInt64, isLast: Bool)? {
        // Allow a trailing page from another stream. Each page is at most 27 + 255 + 255 * 255 bytes.
        let count = Int(min(size, 2 * 65_307))
        try file.seek(toOffset: size - UInt64(count))
        guard let tail = try file.read(upToCount: count) else { return nil }
        let marker = Data("OggS\0".utf8)
        var limit = tail.count
        var pageEnd = tail.count
        while let range = tail.range(of: marker, options: .backwards, in: 0..<limit) {
            let p = range.lowerBound
            limit = p
            guard p + 27 <= pageEnd else { continue }
            let body = p + 27 + Int(tail[p + 26])
            guard body <= pageEnd,
                  tail[(p + 27)..<body].reduce(body, { $0 + Int($1) }) == pageEnd else { continue }
            if tail.littleEndian(at: p + 14, as: UInt32.self) != serial {
                // A new stream starting after the audio ended is a chained recording.
                // Its total duration cannot be inferred from the first stream.
                guard tail[p + 5] & 2 == 0 else { return nil }
                pageEnd = p
                continue
            }
            guard tail[p + 5] & 4 != 0 else { return nil }
            let value = tail.littleEndian(at: p + 6, as: UInt64.self)
            return value <= Int64.max ? (value, pageEnd == tail.count) : nil
        }
        return nil
    }
}

private extension Data {
    func littleEndian<T: FixedWidthInteger>(at offset: Int, as type: T.Type) -> T {
        withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: type)) }
    }
}
