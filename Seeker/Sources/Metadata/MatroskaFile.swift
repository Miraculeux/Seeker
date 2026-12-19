import Foundation

/// Native Matroska (MKV / MKA / WebM) tag reader & writer.
///
/// Matroska is built on EBML — variable-length element IDs and sizes nested
/// in a tree. The two metadata-bearing elements live as direct children of
/// `Segment`:
///   * `Tags`        — one or more `Tag` elements, each with `Targets` and
///                     a list of `SimpleTag(TagName, TagString)` entries.
///   * `Attachments` — `AttachedFile`(FileName, FileMimeType, FileData,
///                     FileUID) entries; we use the first image one as cover.
///
/// Writing preserves Segment/Cluster offsets by replacing old metadata and
/// SeekHead elements with equally sized Void elements. New tags and artwork
/// are appended to an unknown-length Segment; unchanged media is streamed.
enum MatroskaError: Error, LocalizedError {
    case notMatroska
    case truncated
    var errorDescription: String? {
        switch self {
        case .notMatroska: return localized("File is not a valid Matroska/EBML container")
        case .truncated:   return localized("Matroska file is truncated")
        }
    }
}

struct MatroskaFile {

    let url: URL
    /// Decoded tag entries (Vorbis-style keys).
    let entries: [(key: String, value: String)]
    /// First image attachment, if any.
    let cover: (data: Data, mime: String)?

    // MARK: - Read

    /// Read tags + cover from a Matroska file.
    ///
    /// We deliberately avoid `Data(contentsOf: .mappedIfSafe)` here:
    /// for multi-GB MKVs that call frequently falls back to a full file
    /// copy into memory (sandboxed paths, network volumes, large files all
    /// defeat mmap), which can take minutes. Instead we open a `FileHandle`
    /// and read only the small ranges we actually need:
    ///   1. A small head buffer to locate EBML header + Segment header + SeekHead.
    ///   2. For each interesting element (Tags, Attachments) the SeekHead
    ///      points to, just enough bytes to cover the element body.
    /// Total bytes read for a typical 5 GB MKV: a few hundred KB.
    static func read(_ url: URL) throws -> MatroskaFile {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        try handle.seek(toOffset: 0)

        // 1. Read the head: enough for EBML header + Segment header + SeekHead.
        //    SeekHead is normally <2 KB; 64 KB gives plenty of headroom.
        let headLen = min(UInt64(64 * 1024), fileSize)
        let head = handle.readData(ofLength: Int(headLen))
        guard head.count >= 4,
              head[0] == 0x1A, head[1] == 0x45, head[2] == 0xDF, head[3] == 0xA3
        else { throw MatroskaError.notMatroska }

        // 2. Locate Segment in the head buffer.
        var p = 0
        var segmentBodyAbs: UInt64 = 0
        var segmentBodyEndAbs: UInt64 = fileSize
        while p < head.count {
            guard let (id, idLen) = EBML.readID(head, at: p),
                  let (size, sizeLen, isUnknown) = EBML.readSize(head, at: p + idLen)
            else { break }
            let bodyStartAbs = UInt64(p + idLen + sizeLen)
            if id == EBML.IDs.segment {
                segmentBodyAbs = bodyStartAbs
                guard isUnknown || size <= fileSize - bodyStartAbs else { throw MatroskaError.truncated }
                segmentBodyEndAbs = isUnknown ? fileSize : bodyStartAbs + size
                break
            }
            p = isUnknown ? head.count : Int(bodyStartAbs + size)
        }
        guard segmentBodyAbs > 0 else { throw MatroskaError.notMatroska }

        var entries: [(String, String)] = []
        var cover: (Data, String)?
        var segmentTitle: String?
        var budget = MediaFileIO.MetadataBudget()
        func result() -> MatroskaFile {
            if let segmentTitle, !entries.contains(where: { $0.0 == "TITLE" }) {
                entries.insert(("TITLE", segmentTitle), at: 0)
            }
            return MatroskaFile(url: url, entries: entries, cover: cover)
        }

        // 3. Try the SeekHead fast path. We slice the head buffer to give the
        //    existing decoders a Data + offset view starting at the Segment body.
        let segmentRelOffset = Int(segmentBodyAbs)
        if segmentRelOffset < head.count {
            let segBodyEndInHead = min(Int(segmentBodyEndAbs), head.count)
            let seekTargets = readSeekHeadTargets(
                head,
                segmentBodyStart: segmentRelOffset,
                segmentBodyEnd: segBodyEndInHead
            )
            // An incomplete or stale index must not hide unindexed metadata.
            func indexedRange(_ id: UInt64) throws -> Range<UInt64>? {
                guard let off = seekTargets[id], off < segmentBodyEndAbs - segmentBodyAbs else { return nil }
                do {
                    let header = try readHeader(handle, at: segmentBodyAbs + off, end: segmentBodyEndAbs)
                    return header.id == id ? header.body..<header.end : nil
                } catch MatroskaError.truncated {
                    return nil
                }
            }
            if let info = try indexedRange(EBML.IDs.info),
               let tags = try indexedRange(EBML.IDs.tags),
               let attachments = try indexedRange(EBML.IDs.attachments) {
                let properties = try budget.read(handle, at: info.lowerBound, count: info.upperBound - info.lowerBound)
                segmentTitle = try titleFields(properties).title
                let text = try budget.read(handle, at: tags.lowerBound, count: tags.upperBound - tags.lowerBound)
                entries = try decodeTags(text)
                let images = try budget.read(handle, at: attachments.lowerBound,
                                             count: attachments.upperBound - attachments.lowerBound)
                cover = try decodeAttachments(images).cover
                return result()
            }
        }

        // 4. Seek over Segment children, including Clusters: without a SeekHead,
        //    metadata can still follow the media (including files we wrote).
        var abs = segmentBodyAbs
        while abs < segmentBodyEndAbs {
            try Task.checkCancellation()
            let header = try readHeader(handle, at: abs, end: segmentBodyEndAbs)
            switch header.id {
            case EBML.IDs.info:
                let body = try budget.read(handle, at: header.body, count: header.end - header.body)
                segmentTitle = try titleFields(body).title
            case EBML.IDs.tags:
                let body = try budget.read(handle, at: header.body, count: header.end - header.body)
                entries.append(contentsOf: try decodeTags(body))
            case EBML.IDs.attachments where cover == nil:
                let body = try budget.read(handle, at: header.body, count: header.end - header.body)
                cover = try decodeAttachments(body).cover
            default:
                break
            }
            abs = header.end
        }
        return result()
    }

    /// Read SeekHead at the start of the Segment body and return a map of
    /// `SeekID -> SeekPosition` (offsets relative to the start of the
    /// Segment body). Returns empty if no SeekHead is found in the first
    /// few children.
    private static func readSeekHeadTargets(_ data: Data,
                                            segmentBodyStart: Int,
                                            segmentBodyEnd: Int) -> [UInt64: UInt64] {
        var out: [UInt64: UInt64] = [:]
        var p = segmentBodyStart
        // Look at up to the first 4 Segment children (a SeekHead is almost
        // always the first one, occasionally the second).
        for _ in 0..<4 {
            guard p < segmentBodyEnd,
                  let (id, idLen) = EBML.readID(data, at: p),
                  let (size, sizeLen, _) = EBML.readSize(data, at: p + idLen)
            else { return out }
            let bodyStart = p + idLen + sizeLen
            let bodyEnd = min(bodyStart + Int(size), segmentBodyEnd)
            if id == EBML.IDs.seekHead {
                var q = bodyStart
                while q < bodyEnd {
                    guard let (eid, eidLen) = EBML.readID(data, at: q),
                          let (esize, esizeLen, _) = EBML.readSize(data, at: q + eidLen)
                    else { break }
                    let eBody = q + eidLen + esizeLen
                    let eEnd = min(eBody + Int(esize), bodyEnd)
                    if eid == EBML.IDs.seek {
                        var seekID: UInt64?
                        var seekPos: UInt64?
                        var r = eBody
                        while r < eEnd {
                            guard let (cid, cidLen) = EBML.readID(data, at: r),
                                  let (csize, csizeLen, _) = EBML.readSize(data, at: r + cidLen)
                            else { break }
                            let cBody = r + cidLen + csizeLen
                            guard cBody <= eEnd, csize <= 8, Int(csize) <= eEnd - cBody else { break }
                            let cEnd = cBody + Int(csize)
                            let payload = data.subdata(in: cBody..<cEnd)
                            if cid == EBML.IDs.seekID {
                                // SeekID payload is itself a VINT-encoded ID.
                                var v: UInt64 = 0
                                for b in payload { v = (v << 8) | UInt64(b) }
                                seekID = v
                            } else if cid == EBML.IDs.seekPosition {
                                var v: UInt64 = 0
                                for b in payload { v = (v << 8) | UInt64(b) }
                                seekPos = v
                            }
                            r = cEnd
                        }
                        if let sid = seekID, let sp = seekPos { out[sid] = sp }
                    }
                    q = eEnd
                }
                return out
            }
            p = bodyEnd
        }
        return out
    }

    private static func readElement(_ data: Data, at offset: inout Int, end: Int) throws
        -> (id: UInt64, body: Range<Int>) {
        guard let (id, idLen) = EBML.readID(data, at: offset),
              let (size, sizeLen, unknown) = EBML.readSize(data, at: offset + idLen), !unknown
        else { throw MatroskaError.truncated }
        let start = offset + idLen + sizeLen
        guard Int(size) <= end - start else { throw MatroskaError.truncated }
        offset = start + Int(size)
        return (id, start..<offset)
    }

    private static func titleFields(_ data: Data) throws -> (title: String?, ranges: [Range<Int>]) {
        var p = 0
        var title: String?
        var ranges: [Range<Int>] = []
        while p < data.count {
            let start = p
            let (id, body) = try readElement(data, at: &p, end: data.count)
            if id == EBML.IDs.title {
                title = String(data: data[body], encoding: .utf8)
                ranges.append(start..<p)
            } else if id == EBML.IDs.crc32 {
                ranges.append(start..<p)
            }
        }
        return (title, ranges)
    }

    private static func decodeTags(_ data: Data) throws -> [(String, String)] {
        var out: [(String, String)] = []
        var p = 0
        while p < data.count {
            let tag = try readElement(data, at: &p, end: data.count)
            guard tag.id == EBML.IDs.tag else { continue }
            var q = tag.body.lowerBound
            while q < p {
                let item = try readElement(data, at: &q, end: p)
                if item.id == EBML.IDs.simpleTag,
                   let (n, v) = try decodeSimpleTag(data, start: item.body.lowerBound, end: q) {
                    guard out.count < 65_536 else { throw CocoaError(.fileReadTooLarge) }
                    out.append((mapTagNameToVorbis(n), v))
                }
            }
        }
        return out
    }

    private static func decodeSimpleTag(_ data: Data, start: Int, end: Int) throws -> (String, String)? {
        var name: String?
        var value: String?
        var p = start
        while p < end {
            let (id, body) = try readElement(data, at: &p, end: end)
            let payload = data[body]
            switch id {
            case EBML.IDs.tagName:    name  = String(data: payload, encoding: .utf8)
            case EBML.IDs.tagString:  value = String(data: payload, encoding: .utf8)
            default: break
            }
        }
        if let n = name, let v = value { return (n, v) }
        return nil
    }

    private static func decodeAttachments(_ data: Data, selectCover: Bool = true) throws
        -> (cover: (Data, String)?, otherFiles: [Range<Int>]) {
        var p = 0
        let end = data.count
        var cover: (Data, String)?
        var otherFiles: [Range<Int>] = []
        while p < end {
            let start = p
            let file = try readElement(data, at: &p, end: end)
            if file.id == EBML.IDs.attachedFile {
                var mime: String?
                var fileData: Range<Int>?
                var q = file.body.lowerBound
                while q < p {
                    let (id, body) = try readElement(data, at: &q, end: p)
                    switch id {
                    case EBML.IDs.fileMimeType: mime = String(data: data[body], encoding: .ascii)
                    case EBML.IDs.fileData:     fileData = body
                    default: break
                    }
                }
                if selectCover, cover == nil, let m = mime, m.lowercased().hasPrefix("image/"),
                   let d = fileData, !d.isEmpty {
                    cover = (data.subdata(in: d), m)
                } else {
                    guard otherFiles.count < 65_536 else { throw CocoaError(.fileReadTooLarge) }
                    otherFiles.append(start..<p)
                }
            }
        }
        return (cover, otherFiles)
    }

    // MARK: - Write

    static func write(url: URL,
                      entries: [(key: String, value: String)],
                      cover: (data: Data, mime: String)?) throws {
        try MediaFileIO.rewrite(url) { input, fileSize, output in
            guard fileSize >= 4,
                  try MediaFileIO.read(input, at: 0, count: 4) == Data([0x1A, 0x45, 0xDF, 0xA3])
            else { throw MatroskaError.notMatroska }
            var p: UInt64 = 0
            var foundSegment = false
            while p < fileSize {
                let element = try readHeader(input, at: p, end: fileSize)
                if element.id != EBML.IDs.segment {
                    try MediaFileIO.copy(input, to: output, range: p..<element.end)
                    p = element.end
                    continue
                }
                foundSegment = true
                try MediaFileIO.copy(input, to: output, range: p..<(p + UInt64(element.idLength)))
                var unknown = Data(repeating: 0xFF, count: element.sizeLength)
                unknown[0] = UInt8(0xFF >> (element.sizeLength - 1))
                try output.write(contentsOf: unknown)
                var q = element.body
                var pendingVoid: UInt64 = 0
                var attachments = cover.map(buildCoverFile) ?? Data()
                var budget = MediaFileIO.MetadataBudget()
                var replacedCover = false
                while q < element.end {
                    let child = try readHeader(input, at: q, end: element.end)
                    switch child.id {
                    case EBML.IDs.attachments:
                        let body = try budget.read(input, at: child.body, count: child.end - child.body)
                        let decoded = try decodeAttachments(body, selectCover: !replacedCover)
                        if decoded.cover != nil { replacedCover = true }
                        for range in decoded.otherFiles { attachments.append(body[range]) }
                        pendingVoid += child.end - q
                    case EBML.IDs.seekHead, EBML.IDs.tags, EBML.IDs.crc32, 0xEC:
                        pendingVoid += child.end - q
                    default:
                        if pendingVoid > 0 {
                            try writeVoid(length: pendingVoid, to: output)
                            pendingVoid = 0
                        }
                        var cursor = q
                        if child.id == EBML.IDs.info {
                            let body = try budget.read(input, at: child.body, count: child.end - child.body)
                            let fields = try titleFields(body)
                            // Edited titles live in Tags. Void the obsolete title and its checksum
                            // without moving clusters or changing the size of Segment Info.
                            if let title = fields.title, title != entries.first(where: { $0.key == "TITLE" })?.value {
                                for range in fields.ranges {
                                    try MediaFileIO.copy(input, to: output, range: cursor..<(child.body + UInt64(range.lowerBound)))
                                    try writeVoid(length: UInt64(range.count), to: output)
                                    cursor = child.body + UInt64(range.upperBound)
                                }
                            }
                        }
                        try MediaFileIO.copy(input, to: output, range: cursor..<child.end)
                    }
                    q = child.end
                }
                // Trailing metadata needs no placeholder: reuse its space so
                // repeated edits don't append another dead tag/artwork block.
                try output.write(contentsOf: buildTagsElement(entries: entries))
                if !attachments.isEmpty {
                    try output.write(contentsOf: EBML.element(id: EBML.IDs.attachments, payload: attachments))
                }
                try MediaFileIO.copy(input, to: output, range: element.end..<fileSize)
                break
            }
            guard foundSegment else { throw MatroskaError.notMatroska }
        }
    }

    private static func readHeader(_ input: FileHandle, at offset: UInt64, end: UInt64)
        throws -> (id: UInt64, idLength: Int, sizeLength: Int, body: UInt64, end: UInt64) {
        let header = try MediaFileIO.read(input, at: offset, count: Int(min(16, end - offset)))
        guard let (id, idLength) = EBML.readID(header, at: 0),
              let (size, sizeLength, unknown) = EBML.readSize(header, at: idLength)
        else { throw MatroskaError.truncated }
        let body = offset + UInt64(idLength + sizeLength)
        guard body <= end, unknown || size <= end - body else { throw MatroskaError.truncated }
        return (id, idLength, sizeLength, body, unknown ? end : body + size)
    }

    private static func writeVoid(length: UInt64, to output: FileHandle) throws {
        for width in 1...8 where length >= UInt64(width + 1) {
            let payload = length - UInt64(width + 1)
            if payload < (UInt64(1) << (7 * width)) - 1 {
                var header = Data([0xEC])
                var size = [UInt8](repeating: 0, count: width)
                for i in 0..<width {
                    size[width - i - 1] = UInt8(truncatingIfNeeded: payload >> (8 * i))
                }
                size[0] |= UInt8(0x80 >> (width - 1))
                header.append(contentsOf: size)
                try output.write(contentsOf: header)
                try MediaFileIO.writeZeros(payload, to: output)
                return
            }
        }
        throw MatroskaError.truncated
    }

    // MARK: - Element builders

    /// Build a `Tags` element. We emit one `Tag` with TargetTypeValue=50
    /// (Album/Movie/etc.) containing every entry as a SimpleTag — this is
    /// the level that Matroska players typically look at for file-wide
    /// metadata. Track/disc numbers piggy-back as PART_NUMBER / TOTAL_PARTS
    /// per the standard tag table.
    private static func buildTagsElement(entries: [(key: String, value: String)]) -> Data {
        var simpleTags = Data()
        for (rawKey, value) in entries where !value.isEmpty {
            let mkvName = mapVorbisToTagName(rawKey.uppercased())
            simpleTags.append(buildSimpleTag(name: mkvName, value: value))
        }

        var targets = Data()
        targets.append(EBML.element(id: EBML.IDs.targetTypeValue,
                                    payload: EBML.encodeUInt(50)))

        var tagBody = Data()
        tagBody.append(EBML.element(id: EBML.IDs.targets, payload: targets))
        tagBody.append(simpleTags)

        let tagElem = EBML.element(id: EBML.IDs.tag, payload: tagBody)
        return EBML.element(id: EBML.IDs.tags, payload: tagElem)
    }

    private static func buildSimpleTag(name: String, value: String) -> Data {
        var body = Data()
        body.append(EBML.element(id: EBML.IDs.tagName,    payload: Data(name.utf8)))
        body.append(EBML.element(id: EBML.IDs.tagString,  payload: Data(value.utf8)))
        return EBML.element(id: EBML.IDs.simpleTag, payload: body)
    }

    private static func buildCoverFile(cover: (data: Data, mime: String)) -> Data {
        var fileBody = Data()
        let fileName = cover.mime.contains("png") ? "cover.png" : "cover.jpg"
        fileBody.append(EBML.element(id: EBML.IDs.fileDescription,
                                     payload: Data("Cover (front)".utf8)))
        fileBody.append(EBML.element(id: EBML.IDs.fileName,
                                     payload: Data(fileName.utf8)))
        fileBody.append(EBML.element(id: EBML.IDs.fileMimeType,
                                     payload: Data(cover.mime.utf8)))
        // Stable UID derived from data hash (any non-zero unsigned int works).
        var uid: UInt64 = 0xDEADBEEF
        for (i, b) in cover.data.prefix(64).enumerated() {
            uid &+= UInt64(b) &* UInt64(i + 1)
        }
        if uid == 0 { uid = 1 }
        fileBody.append(EBML.element(id: EBML.IDs.fileUID,
                                     payload: EBML.encodeUInt(uid)))
        fileBody.append(EBML.element(id: EBML.IDs.fileData,
                                     payload: cover.data))
        return EBML.element(id: EBML.IDs.attachedFile, payload: fileBody)
    }

    // MARK: - Tag name mapping

    /// Map Matroska standard tag names → our Vorbis-style internal names.
    private static func mapTagNameToVorbis(_ name: String) -> String {
        switch name.uppercased() {
        case "TITLE":          return "TITLE"
        case "ARTIST":         return "ARTIST"
        case "ALBUM":          return "ALBUM"
        case "ALBUM_ARTIST":   return "ALBUMARTIST"
        case "DATE_RELEASED",
             "DATE_RECORDED",
             "DATE":           return "DATE"
        case "GENRE":          return "GENRE"
        case "COMPOSER":       return "COMPOSER"
        case "COMMENT":        return "COMMENT"
        case "PART_NUMBER":    return "TRACKNUMBER"
        case "TOTAL_PARTS":    return "TRACKTOTAL"
        case "DISC_NUMBER",
             "DISCNUMBER":     return "DISCNUMBER"
        case "TOTAL_DISCS",
             "DISCTOTAL":      return "DISCTOTAL"
        default:               return name.uppercased()
        }
    }

    private static func mapVorbisToTagName(_ key: String) -> String {
        switch key {
        case "TITLE":        return "TITLE"
        case "ARTIST":       return "ARTIST"
        case "ALBUM":        return "ALBUM"
        case "ALBUMARTIST":  return "ALBUM_ARTIST"
        case "DATE":         return "DATE_RELEASED"
        case "GENRE":        return "GENRE"
        case "COMPOSER":     return "COMPOSER"
        case "COMMENT":      return "COMMENT"
        case "TRACKNUMBER":  return "PART_NUMBER"
        case "TRACKTOTAL":   return "TOTAL_PARTS"
        case "DISCNUMBER":   return "DISC_NUMBER"
        case "DISCTOTAL":    return "TOTAL_DISCS"
        default:             return key
        }
    }
}

// MARK: - EBML primitives (file-private)

fileprivate enum EBML {

    enum IDs {
        // Top-level
        static let ebmlHeader: UInt64    = 0x1A45DFA3
        static let segment: UInt64       = 0x18538067
        static let segmentBytes = Data([0x18, 0x53, 0x80, 0x67])
        // Segment children we care about
        static let seekHead: UInt64      = 0x114D9B74
        static let info: UInt64          = 0x1549A966
        static let title: UInt64         = 0x7BA9
        static let crc32: UInt64         = 0xBF
        static let seek: UInt64          = 0x4DBB
        static let seekID: UInt64        = 0x53AB
        static let seekPosition: UInt64  = 0x53AC
        static let cluster: UInt64       = 0x1F43B675
        static let tags: UInt64          = 0x1254C367
        static let attachments: UInt64   = 0x1941A469
        // Tag children
        static let tag: UInt64           = 0x7373
        static let targets: UInt64       = 0x63C0
        static let targetTypeValue: UInt64 = 0x68CA
        static let simpleTag: UInt64     = 0x67C8
        static let tagName: UInt64       = 0x45A3
        static let tagString: UInt64     = 0x4487
        // Attachment children
        static let attachedFile: UInt64    = 0x61A7
        static let fileDescription: UInt64 = 0x467E
        static let fileName: UInt64        = 0x466E
        static let fileMimeType: UInt64    = 0x4660
        static let fileData: UInt64        = 0x465C
        static let fileUID: UInt64         = 0x46AE
    }

    /// Read an EBML element ID at `at` (preserving its leading-1 marker).
    /// Returns the ID interpreted as a UInt64 and the byte length consumed.
    static func readID(_ data: Data, at offset: Int) -> (UInt64, Int)? {
        guard offset < data.count else { return nil }
        let first = data[offset]
        guard first != 0 else { return nil }
        // Find the position of the leading 1 → length 1..4.
        var len = 0
        for n in 1...4 {
            if first & UInt8(0x80 >> (n - 1)) != 0 { len = n; break }
        }
        guard len > 0, offset + len <= data.count else { return nil }
        var v: UInt64 = 0
        for i in 0..<len {
            v = (v << 8) | UInt64(data[offset + i])
        }
        return (v, len)
    }

    /// Read an EBML VINT-size at `at`. Strips the marker bit. Returns
    /// (value, byteLength, isUnknown).
    static func readSize(_ data: Data, at offset: Int) -> (UInt64, Int, Bool)? {
        guard offset < data.count else { return nil }
        let first = data[offset]
        guard first != 0 else { return nil }
        var len = 0
        for n in 1...8 {
            if first & UInt8(0x80 >> (n - 1)) != 0 { len = n; break }
        }
        guard len > 0, offset + len <= data.count else { return nil }
        // Strip marker bit from first byte.
        let mask: UInt8 = UInt8((1 << (8 - len)) - 1)
        var v: UInt64 = UInt64(first & mask)
        for i in 1..<len {
            v = (v << 8) | UInt64(data[offset + i])
        }
        // Detect "unknown size": all data bits set.
        let maxVal: UInt64 = (UInt64(1) << UInt64(7 * len)) - 1
        return (v, len, v == maxVal)
    }

    /// Encode an unsigned integer as a VINT-encoded SIZE (with marker bit).
    static func encodeSize(_ value: UInt64) -> Data {
        for n in 1...8 {
            let max: UInt64 = (UInt64(1) << UInt64(7 * n)) - 1
            if value < max {     // strict-less so we never collide with "unknown"
                var bytes = [UInt8](repeating: 0, count: n)
                var v = value
                for i in stride(from: n - 1, through: 1, by: -1) {
                    bytes[i] = UInt8(v & 0xFF); v >>= 8
                }
                bytes[0] = UInt8(v) | UInt8(0x80 >> (n - 1))
                return Data(bytes)
            }
        }
        // Fallback (shouldn't happen for our payload sizes).
        return Data([0xFF])
    }

    /// Encode an unsigned integer payload (variable 1..8 bytes, big-endian).
    static func encodeUInt(_ value: UInt64) -> Data {
        if value == 0 { return Data([0]) }
        var v = value
        var bytes: [UInt8] = []
        while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
        return Data(bytes)
    }

    /// Encode element ID `id` (4-byte form preserving its marker bit) as bytes.
    static func encodeID(_ id: UInt64) -> Data {
        // Determine ID byte length by inspecting the high-bit of the topmost byte.
        // IDs in our table are 2 or 4 bytes.
        var bytes: [UInt8] = []
        var v = id
        while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
        return Data(bytes)
    }

    /// Build an EBML element: ID + VINT(size) + payload.
    static func element(id: UInt64, payload: Data) -> Data {
        var d = Data()
        d.append(encodeID(id))
        d.append(encodeSize(UInt64(payload.count)))
        d.append(payload)
        return d
    }
}
