import Foundation
import XCTest
@testable import Seeker

final class MediaMetadataServiceTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = try MetadataTestFixtures.makeDirectory()
    }

    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func fixture(_ ext: String, bytes: Data? = nil) throws -> URL {
        let url = root.appendingPathComponent("\(UUID().uuidString).\(ext)")
        try (bytes ?? MetadataTestFixtures.container(for: ext)).write(to: url)
        return url
    }

    private var metadata: MediaMetadata {
        MediaMetadata(tags: [.init(key: "title", value: "Synthetic title"),
                             .init(key: "artist", value: "Test artist"),
                             .init(key: "album", value: "Test album")])
    }

    private func assertRoundTrip(_ extensions: [String], cover: Bool = false) async throws {
        var input = metadata
        if cover { input.coverArt = try MetadataTestFixtures.imageData(type: .png) }
        for ext in extensions {
            let url = try fixture(ext)
            let before = try await MediaMetadataService.read(url)
            XCTAssertTrue(before.tags.isEmpty, ext)
            try MediaMetadataService.write(input, to: url)
            let output = try await MediaMetadataService.read(url)
            XCTAssertEqual(output.title, input.title, ext)
            XCTAssertEqual(output.artist, input.artist, ext)
            XCTAssertEqual(output.album, input.album, ext)
            XCTAssertTrue(output.tags.allSatisfy { $0.key == $0.key.uppercased() }, ext)
            if cover {
                XCTAssertEqual(output.coverArt, input.coverArt, ext)
                XCTAssertEqual(output.coverMimeType, "image/png", ext)
            }
            XCTAssertNotNil(try Data(contentsOf: url).range(of: MetadataTestFixtures.payload), ext)
        }
    }

    func testExtensionRoutingIsCaseInsensitiveAndSetsAreDisjoint() {
        let writable: Set<String> = [
            "flac", "mp3", "m4a", "m4b", "mp4", "m4v", "mov", "alac",
            "aiff", "aif", "aifc", "mka", "mkv", "webm", "avi", "dsf", "dff"
        ]
        let readOnly: Set<String> = ["wav", "aac", "ogg", "opus", "wma", "ts", "mpg",
                                     "mpeg", "wmv", "flv"]
        XCTAssertEqual(MediaMetadataService.writableExtensions, writable)
        XCTAssertEqual(MediaMetadataService.readOnlyExtensions, readOnly)
        for ext in writable.union(readOnly) {
            let url = root.appendingPathComponent("fixture.\(ext.uppercased())")
            XCTAssertTrue(MediaMetadataService.isReadable(url), ext)
            XCTAssertEqual(MediaMetadataService.isSupported(url), writable.contains(ext), ext)
            XCTAssertEqual(MediaMetadataService.isReadOnly(url), readOnly.contains(ext), ext)
        }
        for name in ["image.jpg", "audio.mp3.backup", "no-extension", ".mp3"] {
            let url = root.appendingPathComponent(name)
            XCTAssertFalse(MediaMetadataService.isReadable(url), name)
            XCTAssertFalse(MediaMetadataService.isSupported(url), name)
            XCTAssertFalse(MediaMetadataService.isReadOnly(url), name)
        }
    }

    func testUnsupportedReadAndWriteUseDistinctErrorsWithoutChangingFile() async throws {
        let bytes = Data("not media".utf8)
        let url = try fixture("xyz", bytes: bytes)
        do {
            _ = try await MediaMetadataService.read(url)
            XCTFail("Unsupported read must throw")
        } catch {
            XCTAssertEqual((error as NSError).domain, "MediaMetadataService")
            XCTAssertEqual((error as NSError).code, 1)
        }
        XCTAssertThrowsError(try MediaMetadataService.write(metadata, to: url)) { error in
            XCTAssertEqual((error as NSError).domain, "MediaMetadataService")
            XCTAssertEqual((error as NSError).code, 2)
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testReadOnlyFormatsRefuseWritesAndMalformedWAVReadsBestEffort() async throws {
        let bytes = Data("invalid read-only media".utf8)
        for ext in MediaMetadataService.readOnlyExtensions {
            let url = try fixture(ext.uppercased(), bytes: bytes)
            XCTAssertThrowsError(try MediaMetadataService.write(metadata, to: url)) { error in
                XCTAssertEqual((error as NSError).domain, "MediaMetadataService")
                XCTAssertEqual((error as NSError).code, 3)
            }
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
        let wav = try fixture("wav", bytes: bytes)
        let output = try await MediaMetadataService.read(wav)
        XCTAssertTrue(output.tags.isEmpty)
        XCTAssertNil(output.vendor)
        XCTAssertNil(output.coverArt)
    }

    func testLegacyContainerTitlesCanBeEditedAndCleared() async throws {
        let title = Data("Original".utf8)
        let text = Data([0, UInt8(title.count), 0x55, 0xC4]) + title
        let name = MetadataTestFixtures.integer(UInt64(8 + text.count)) + Data([0xA9, 0x6E, 0x61, 0x6D]) + text
        let mov = MetadataTestFixtures.atom("moov", MetadataTestFixtures.atom("udta", name))
        let checksum = MetadataTestFixtures.element([0xBF], Data(count: 4))
        let info = MetadataTestFixtures.element([0x15, 0x49, 0xA9, 0x66],
                                                checksum + MetadataTestFixtures.element([0x7B, 0xA9], title))
        let mka = MetadataTestFixtures.element([0x1A, 0x45, 0xDF, 0xA3], Data())
            + MetadataTestFixtures.element([0x18, 0x53, 0x80, 0x67], info)
        for (ext, bytes) in [("mov", mov), ("mka", mka)] {
            let url = try fixture(ext, bytes: bytes)
            let original = try await MediaMetadataService.read(url)
            XCTAssertEqual(original.title, "Original", ext)
            try MediaMetadataService.write(metadata, to: url)
            let edited = try await MediaMetadataService.read(url)
            XCTAssertEqual(edited.title, metadata.title, ext)
            XCTAssertNil(try Data(contentsOf: url).range(of: title), ext)
            try MediaMetadataService.write(MediaMetadata(), to: url)
            let cleared = try await MediaMetadataService.read(url)
            XCTAssertNil(cleared.title, ext)
        }
    }

    func testCustomID3TagsRoundTripAcrossEmbeddedContainers() async throws {
        let input = MediaMetadata(tags: [.init(key: "mood", value: "轻松")])
        for ext in ["mp3", "aiff", "dsf", "dff"] {
            let url = try fixture(ext)
            try MediaMetadataService.write(input, to: url)
            let output = try await MediaMetadataService.read(url)
            XCTAssertEqual(output.first("MOOD"), "轻松", ext)
        }
    }

    func testMP3RoutingInfersCoverMIMEAndPreservesAudio() async throws {
        try await assertRoundTrip(["MP3"], cover: true)
        let url = try fixture("mp3")
        var input = metadata
        input.coverArt = Data([1, 2, 3])
        try MediaMetadataService.write(input, to: url)
        let output = try await MediaMetadataService.read(url)
        XCTAssertEqual(output.coverArt, input.coverArt)
        XCTAssertEqual(output.coverMimeType, "image/jpeg")
    }

    private func oggPage(_ body: Data, flags: UInt8, sequence: UInt8, granule: UInt64 = 0) -> Data {
        var page = Data("OggS\0".utf8) + Data([flags])
        page += MetadataTestFixtures.integer(granule, width: 8, littleEndian: true)
        page += Data([1, 0, 0, 0, sequence, 0, 0, 0, 0, 0, 0, 0])
        var lengths = Data(repeating: 255, count: body.count / 255)
        if lengths.count < 255 { lengths.append(UInt8(body.count % 255)) }
        page.append(UInt8(lengths.count))
        return page + lengths + body
    }

    func testOggVorbisInfoAndFrontCoverAcrossPages() async throws {
        let head = Data("\u{1}vorbis".utf8) + Data([0, 0, 0, 0, 2, 68, 172, 0, 0])
            + Data(count: 12) + Data([0xB8, 1])
        let png = try MetadataTestFixtures.imageData(type: .png)
        var picture = FlacPicture(pictureType: 4, mimeType: "image/png", description: "",
                                  width: 4, height: 3, depth: 24, colors: 0, data: Data([1]))
        let back = picture.encode().base64EncodedString()
        picture.pictureType = 3
        picture.data = png
        let comment = VorbisComment(vendor: "Test", entries: [
            ("title", "夜曲"), ("ARTIST", "Artist"), ("ALBUM", "Album"),
            ("GENRE", "Jazz"), ("DATE", "2026"), ("METADATA_BLOCK_PICTURE", back),
            ("COMMENT", String(repeating: "a", count: 64_800)),
            ("METADATA_BLOCK_PICTURE", picture.encode().base64EncodedString(options: .lineLength64Characters))
        ])
        let tags = Data("\u{3}vorbis".utf8) + comment.encode() + Data([1])
        var bytes = oggPage(head, flags: 2, sequence: 0)
        bytes += oggPage(tags.prefix(65_025), flags: 0, sequence: 1, granule: .max)
        XCTAssertThrowsError(try OggFile.read(fixture("ogg", bytes: bytes)))
        let gap = bytes + oggPage(tags.dropFirst(65_025), flags: 1, sequence: 3)
        let missingPage = try fixture("ogg", bytes: gap)
        XCTAssertThrowsError(try OggFile.read(missingPage))
        bytes += oggPage(tags.dropFirst(65_025), flags: 1, sequence: 2)
        bytes += oggPage(Data([0]), flags: 4, sequence: 3, granule: 44_100 * 65)
        let url = try fixture("OGG", bytes: bytes)
        let md = try await MediaMetadataService.read(url)
        XCTAssertEqual(md.vendor, "Test")
        XCTAssertEqual(md.coverArt, png)
        XCTAssertEqual(md.coverMimeType, "image/png")
        XCTAssertNil(md.first("METADATA_BLOCK_PICTURE"))
        let thumbnail = try await FileInfoView.coverThumbnail(XCTUnwrap(md.coverArt), maxPixels: 3)
        XCTAssertEqual(thumbnail?.width, 3)
        let tech = try OggFile.read(url).techInfo
        let info = try XCTUnwrap(FileInfoView.nativeMediaInfo(tech: tech, metadata: md))
        XCTAssertEqual(info.title, "夜曲")
        XCTAssertEqual(info.artist, "Artist")
        XCTAssertEqual(info.album, "Album")
        XCTAssertEqual(info.genre, "Jazz")
        XCTAssertEqual(info.year, "2026")
        XCTAssertEqual(info.duration, "1:05")
        XCTAssertEqual(info.audioCodec, "Vorbis")
        XCTAssertEqual(info.channels, localized("Stereo"))
        XCTAssertEqual(info.sampleRate, "44.1 kHz")
        XCTAssertEqual(info.audioBitrate, "8 kbps")
    }

    func testOggInfoFindsGenreAndYearAfterSkeletonHeader() throws {
        var skeleton = oggPage(Data("fishead\0".utf8), flags: 2, sequence: 0)
        skeleton[14] = 2
        var trailer = oggPage(Data([0]), flags: 4, sequence: 1)
        trailer[14] = 2
        let head = Data("OpusHead".utf8) + Data([1, 2]) + Data(count: 9)
        for (key, value) in [("GENRE", "Rock"), ("YEAR", "2026")] {
            let tags = Data("OpusTags".utf8) + VorbisComment(vendor: "Test", entries: [(key, value)]).encode()
            var bytes = skeleton + oggPage(head, flags: 2, sequence: 0) + oggPage(tags, flags: 0, sequence: 1)
            bytes += oggPage(Data([0]), flags: 4, sequence: 2, granule: 96_000)
            bytes += trailer
            let file = try OggFile.read(fixture("ogg", bytes: bytes))
            let info = try XCTUnwrap(FileInfoView.nativeMediaInfo(tech: file.techInfo, metadata: file.metadata))
            XCTAssertTrue(info.hasTags)
            XCTAssertEqual(info.genre ?? info.year, value)
            XCTAssertEqual(info.duration, "0:02")
            XCTAssertNil(info.audioBitrate)
        }
    }

    func testOggOpusUsesPreSkipAndRejectsInvalidCommentCount() async throws {
        let head = Data("OpusHead".utf8) + Data([1, 1, 56, 1, 68, 172, 0, 0, 0, 0, 0])
        let first = oggPage(head, flags: 2, sequence: 0)
        let prefix = Data("OpusTags".utf8)
        let invalid = prefix + Data([0, 0, 0, 0, 255, 255, 255, 255])
        let malformed = try fixture("ogg", bytes: first + oggPage(invalid, flags: 0, sequence: 1))
        XCTAssertThrowsError(try OggFile.read(malformed))
        let tags = prefix + VorbisComment(vendor: "Test", entries: [("TITLE", "Opus song")]).encode()
        let bytes = first + oggPage(tags, flags: 0, sequence: 1)
            + oggPage(Data([0]), flags: 4, sequence: 2, granule: 48_312)
        var second = oggPage(head, flags: 2, sequence: 0)
        second[14] = 2
        let chained = try fixture("ogg", bytes: bytes + second)
        XCTAssertNil(try OggFile.read(chained).techInfo.durationSeconds)
        for ext in ["ogg", "opus"] {
            let url = try fixture(ext, bytes: bytes)
            let md = try await MediaMetadataService.read(url)
            XCTAssertEqual(md.title, "Opus song")
            XCTAssertNil(md.coverArt)
            let tech = try OggFile.read(url).techInfo
            XCTAssertEqual(tech.codec, "Opus")
            XCTAssertEqual(tech.sampleRate, 48_000)
            XCTAssertEqual(tech.durationSeconds, 1)
        }
    }

    func testInfoPanelFLACPreviewUsesEmbeddedFrontCover() async throws {
        let url = try fixture("flac")
        let absent = try await FileInfoView.flacCoverThumbnail(at: url, maxPixels: 3)
        XCTAssertNil(absent)

        var file = try FlacFile.read(url)
        var picture = FlacPicture(pictureType: 3, mimeType: "image/jpeg", description: "",
                                  width: 4, height: 3, depth: 24, colors: 0,
                                  data: try MetadataTestFixtures.imageData(type: .jpeg))
        file.setFrontCover(picture)
        picture.pictureType = 4
        picture.data = Data([0])
        file.blocks.insert(FlacBlock(isLast: false, type: FlacBlockType.picture, data: picture.encode()), at: 1)
        try file.write()

        let thumbnail = try await FileInfoView.flacCoverThumbnail(at: url, maxPixels: 3)
        XCTAssertEqual(thumbnail?.width, 3)
    }

    func testFLACRoutingWritesVendorCustomTagsAndCoverDimensions() async throws {
        let url = try fixture("flac")
        var input = metadata
        input.vendor = "Synthetic vendor"
        input.tags.append(.init(key: "mood", value: "Calm"))
        input.coverArt = try MetadataTestFixtures.imageData(type: .png)
        try MediaMetadataService.write(input, to: url)
        let output = try await MediaMetadataService.read(url)
        XCTAssertEqual(output.vendor, "Synthetic vendor")
        XCTAssertEqual(output.title, "Synthetic title")
        XCTAssertEqual(output.first("MOOD"), "Calm")
        XCTAssertEqual(output.coverArt, input.coverArt)
        XCTAssertEqual(output.coverMimeType, "image/png")
        let file = try FlacFile.read(url)
        let picture = try XCTUnwrap(file.firstPicture)
        XCTAssertEqual(picture.width, 4)
        XCTAssertEqual(picture.height, 3)
        XCTAssertEqual(Data(try Data(contentsOf: url).dropFirst(file.audioOffset)),
                       MetadataTestFixtures.payload)
        input.vendor = nil
        try MediaMetadataService.write(input, to: url)
        let rewritten = try await MediaMetadataService.read(url)
        XCTAssertEqual(rewritten.vendor, "Seeker")
    }

    func testMP4ContainerAliasesRouteTagsAndCover() async throws {
        try await assertRoundTrip(["m4a", "m4b", "mp4", "m4v", "mov", "alac"], cover: true)
    }

    func testAIFFContainerAliasesRouteEmbeddedID3AndCover() async throws {
        try await assertRoundTrip(["aiff", "aif", "aifc"], cover: true)
    }

    func testMatroskaContainerAliasesRouteTagsAndAttachments() async throws {
        try await assertRoundTrip(["mka", "mkv", "webm"], cover: true)
    }

    func testAVIAndDSDContainersRouteTagsWithoutChangingMedia() async throws {
        try await assertRoundTrip(["avi"])
        try await assertRoundTrip(["dsf", "dff"], cover: true)
    }

    func testMalformedNativeInputsRejectWritesAndStrictReadersRejectHeaders() async throws {
        let badID3 = ID3v2File.encodeTag(
            frames: [ID3Frame(id: "TIT2", data: ID3Frame.encodeText("old"))], padding: 0).prefix(10)
        for ext in ["flac", "mp3", "mp4", "aiff", "mkv", "avi", "dsf", "dff"] {
            let bytes = ext == "mp3" ? Data(badID3) : Data([0, 1, 2])
            let url = try fixture(ext, bytes: bytes)
            XCTAssertThrowsError(try MediaMetadataService.write(metadata, to: url), ext)
            XCTAssertEqual(try Data(contentsOf: url), bytes, ext)
            do {
                _ = try await MediaMetadataService.read(url)
                XCTFail("Malformed \(ext) header must throw")
            } catch {
                XCTAssertFalse((error as NSError).localizedDescription.isEmpty)
            }
        }
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path)
            .contains { $0.contains(".tmp-") })
    }
}
