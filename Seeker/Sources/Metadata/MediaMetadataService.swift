import Foundation
import AppKit
import AVFoundation

/// Routes media metadata read/write to the right dependency-free parser.
/// Covers audio + video containers; image EXIF stays in `ExifEditor`.
enum MediaMetadataService {

    /// File extensions for which we support full read+write of tag metadata.
    static let writableExtensions: Set<String> = [
        "flac",
        "mp3",
        "m4a", "m4b", "mp4", "m4v", "mov", "alac",
        "aiff", "aif", "aifc",
        "mka", "mkv", "webm",
        "avi",
        "dsf", "dff",
    ]

    /// File extensions we can only *read*. Tag writing
    /// is not implemented for these — the editor opens in read-only mode.
    static let readOnlyExtensions: Set<String> = [
        "wav", "aac", "ogg", "opus", "wma", "ts", "mpg", "mpeg",
        "wmv", "flv",
    ]

    /// True if Seeker can edit (read + write) this file's tags.
    static func isSupported(_ url: URL) -> Bool {
        writableExtensions.contains(url.pathExtension.lowercased())
    }

    /// True if Seeker can at least *read* this file's tags. A superset of
    /// `isSupported`.
    static func isReadable(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return writableExtensions.contains(ext) || readOnlyExtensions.contains(ext)
    }

    /// True when the format is in the read-only set (no native writer).
    static func isReadOnly(_ url: URL) -> Bool {
        readOnlyExtensions.contains(url.pathExtension.lowercased())
    }

    static func read(_ url: URL) async throws -> MediaMetadata {
        switch url.pathExtension.lowercased() {
        case "flac":
            return try mediaMetadata(fromFlac: FlacFile.read(url))
        case "ogg", "opus":
            do {
                return try OggFile.read(url).metadata
            } catch OggFile.ReadError.unsupportedCodec {
                return await readAVAsset(url)
            }
        case "mp3":
            return mediaMetadata(fromID3Decoded: try ID3v2File.read(url).decoded())
        case "m4a", "m4b", "mp4", "m4v", "mov", "alac":
            let decoded = try MP4File.read(url).decoded()
            var md = MediaMetadata(
                vendor: nil,
                tags: decoded.entries.map { .init(key: $0.key, value: $0.value) }
            )
            if let c = decoded.cover {
                md.coverArt = c.data
                md.coverMimeType = c.mime
            }
            return md
        case "aiff", "aif", "aifc":
            return mediaMetadata(fromID3Decoded: try AIFFFile.read(url).decoded())
        case "mka", "mkv", "webm":
            let file = try MatroskaFile.read(url)
            var md = MediaMetadata(
                vendor: nil,
                tags: file.entries.map { .init(key: $0.key, value: $0.value) }
            )
            if let cover = file.cover {
                md.coverArt = cover.data
                md.coverMimeType = cover.mime
            }
            return md
        case "avi":
            return MediaMetadata(
                vendor: nil,
                tags: try AVIFile.read(url).entries
                    .map { .init(key: $0.key, value: $0.value) }
            )
        case "dsf":
            return mediaMetadata(fromID3Decoded: try DSFFile.read(url).decoded())
        case "dff":
            return mediaMetadata(fromID3Decoded: try DFFFile.read(url).decoded())
        default:
            if readOnlyExtensions.contains(url.pathExtension.lowercased()) {
                return await readAVAsset(url)
            }
            throw NSError(domain: "MediaMetadataService", code: 1,
                userInfo: [NSLocalizedDescriptionKey:
                    localized("Unsupported format: .%@", url.pathExtension)])
        }
    }

    static func write(_ md: MediaMetadata, to url: URL) throws {
        switch url.pathExtension.lowercased() {
        case "flac": try writeFlac(md, to: url)
        case "mp3":  try writeMP3(md, to: url)
        case "m4a", "m4b", "mp4", "m4v", "mov", "alac":
            try writeMP4(md, to: url)
        case "aiff", "aif", "aifc":
            try writeAIFF(md, to: url)
        case "mka", "mkv", "webm":
            try writeMatroska(md, to: url)
        case "avi":
            let entries = md.tags.map { (key: $0.key.uppercased(), value: $0.value) }
            try AVIFile.write(url: url, entries: entries)
        case "dsf": try writeDSF(md, to: url)
        case "dff": try writeDFF(md, to: url)
        default:
            if readOnlyExtensions.contains(url.pathExtension.lowercased()) {
                throw NSError(domain: "MediaMetadataService", code: 3,
                    userInfo: [NSLocalizedDescriptionKey:
                        localized("Tags for .%@ are read-only in Seeker.", url.pathExtension)])
            }
            throw NSError(domain: "MediaMetadataService", code: 2,
                userInfo: [NSLocalizedDescriptionKey:
                    localized("Writing tags for .%@ is not supported.", url.pathExtension)])
        }
    }

    // MARK: - Format-specific writers

    private static func writeFlac(_ md: MediaMetadata, to url: URL) throws {
        var file = try FlacFile.read(url)
        let vc = VorbisComment(
            vendor: md.vendor ?? "Seeker",
            entries: md.tags.map { (key: $0.key.uppercased(), value: $0.value) }
        )
        file.setVorbisComment(vc)
        if let data = md.coverArt {
            let mime = md.coverMimeType ?? mimeForImageData(data) ?? "image/jpeg"
            let (w, h) = imageDimensions(data) ?? (0, 0)
            file.setFrontCover(FlacPicture(
                pictureType: 3, mimeType: mime, description: "",
                width: UInt32(w), height: UInt32(h),
                depth: 24, colors: 0, data: data
            ))
        }
        try file.write()
    }

    private static func writeMP3(_ md: MediaMetadata, to url: URL) throws {
        let entries = md.tags.map { (key: $0.key.uppercased(), value: $0.value) }
        try ID3v2File.write(url: url, entries: entries, cover: cover(from: md))
    }

    private static func writeMP4(_ md: MediaMetadata, to url: URL) throws {
        let entries = md.tags.map { (key: $0.key.uppercased(), value: $0.value) }
        let c: MP4File.Cover?
        if let data = md.coverArt {
            c = MP4File.Cover(
                data: data,
                mime: md.coverMimeType ?? mimeForImageData(data) ?? "image/jpeg")
        } else {
            c = nil
        }
        try MP4File.write(url: url, entries: entries, cover: c)
    }

    private static func writeAIFF(_ md: MediaMetadata, to url: URL) throws {
        let entries = md.tags.map { (key: $0.key.uppercased(), value: $0.value) }
        try AIFFFile.write(url: url, entries: entries, cover: cover(from: md))
    }

    private static func writeMatroska(_ md: MediaMetadata, to url: URL) throws {
        let entries = md.tags.map { (key: $0.key.uppercased(), value: $0.value) }
        try MatroskaFile.write(url: url, entries: entries, cover: cover(from: md))
    }

    private static func writeDSF(_ md: MediaMetadata, to url: URL) throws {
        let entries = md.tags.map { (key: $0.key.uppercased(), value: $0.value) }
        try DSFFile.write(url: url, entries: entries, cover: cover(from: md))
    }

    private static func writeDFF(_ md: MediaMetadata, to url: URL) throws {
        let entries = md.tags.map { (key: $0.key.uppercased(), value: $0.value) }
        try DFFFile.write(url: url, entries: entries, cover: cover(from: md))
    }

    // MARK: - Helpers

    private static func mediaMetadata(fromFlac file: FlacFile) throws -> MediaMetadata {
        let vc = try file.vorbisComment
        var md = MediaMetadata(
            vendor: vc.vendor,
            tags: vc.entries.map { .init(key: $0.key, value: $0.value) }
        )
        if let pic = file.firstPicture {
            md.coverArt = pic.data
            md.coverMimeType = pic.mimeType
        }
        return md
    }

    private static func mediaMetadata(
        fromID3Decoded decoded: (entries: [(key: String, value: String)],
                                 cover: (data: Data, mime: String)?)
    ) -> MediaMetadata {
        var md = MediaMetadata(
            vendor: nil,
            tags: decoded.entries.map { .init(key: $0.key, value: $0.value) }
        )
        if let cover = decoded.cover {
            md.coverArt = cover.data
            md.coverMimeType = cover.mime
        }
        return md
    }

    private static func cover(from md: MediaMetadata) -> (Data, String)? {
        guard let data = md.coverArt else { return nil }
        return (data, md.coverMimeType ?? mimeForImageData(data) ?? "image/jpeg")
    }

    private static func mimeForImageData(_ data: Data) -> String? {
        guard data.count >= 4 else { return nil }
        let b = [UInt8](data.prefix(4))
        if b[0] == 0xFF && b[1] == 0xD8 { return "image/jpeg" }
        if b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 { return "image/png" }
        return nil
    }

    private static func imageDimensions(_ data: Data) -> (Int, Int)? {
        guard let img = NSImage(data: data),
              let rep = img.representations.first
        else { return nil }
        return (rep.pixelsWide, rep.pixelsHigh)
    }

    // MARK: - AVAsset read-only fallback

    /// Best-effort tag read via AVFoundation for formats with no native
    /// parser (e.g. WAV, AAC, WMA, MPEG). Returns whatever
    /// `commonMetadata` + `metadata` expose, normalized to upper-case
    /// Vorbis-style keys so it round-trips through `MediaMetadata`.
    private static func readAVAsset(_ url: URL) async -> MediaMetadata {
        let asset = AVURLAsset(url: url)
        var tags: [MediaMetadata.Tag] = []
        var cover: Data?
        var coverMime: String?

        let commonMetadata = (try? await asset.load(.commonMetadata)) ?? []
        let formatMetadata = (try? await asset.load(.metadata)) ?? []
        let items = commonMetadata + formatMetadata

        for item in items {
            let raw = (item.commonKey?.rawValue
                       ?? item.key as? String
                       ?? "").uppercased()
            if raw.isEmpty { continue }
            let key = mapAVKey(raw)
            if raw.contains("ARTWORK") || raw.contains("COVER") || raw == "PIC" || raw == "APIC" || raw == "COVR" {
                if cover == nil, let data = try? await item.load(.dataValue), !data.isEmpty {
                    cover = data
                    coverMime = mimeForImageData(data)
                }
            } else if let str = try? await item.load(.stringValue), !str.isEmpty {
                // Skip duplicate keys (commonMetadata + metadata often overlap).
                if tags.contains(where: { $0.key == key && $0.value == str }) {
                    continue
                }
                tags.append(.init(key: key, value: str))
            }
        }
        return MediaMetadata(vendor: nil, tags: tags,
                             coverArt: cover, coverMimeType: coverMime)
    }

    private static func mapAVKey(_ k: String) -> String {
        switch k {
        case "ALBUMNAME", "ALBUM": return "ALBUM"
        case "TYPE": return "GENRE"
        case "CREATIONDATE": return "DATE"
        case "AUTHOR": return "ARTIST"
        default: return k
        }
    }
}
