import XCTest
@testable import GenStationCore

final class ImageProvenanceTests: XCTestCase {
    // MARK: Fixtures (byte-level; nothing here decodes pixels)

    private func png(extraBeforeIDAT: [Data] = []) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let ihdr = Data([0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0])
        data.append(PNGChunks.chunk(type: "IHDR", payload: ihdr))
        extraBeforeIDAT.forEach { data.append($0) }
        data.append(PNGChunks.chunk(type: "IDAT", payload: Data([0x78, 0x9C, 0x63, 0x60, 0, 0, 0, 2, 0, 1])))
        data.append(PNGChunks.chunk(type: "IEND", payload: Data()))
        return data
    }

    private func segment(_ marker: UInt8, _ payload: Data) -> Data {
        var s = Data([0xFF, marker]); s.appendUInt16BE(UInt16(payload.count + 2)); s.append(payload); return s
    }

    private func jpeg(app: [Data] = []) -> Data {
        var data = Data([0xFF, 0xD8])
        data.append(segment(0xE0, Data("JFIF\0".utf8) + Data([1, 1, 0, 0, 1, 0, 1, 0, 0])))
        app.forEach { data.append($0) }
        data.append(segment(0xDB, Data(repeating: 1, count: 65)))
        data.append(segment(0xDA, Data([1, 1, 0, 0, 0x3F, 0])))
        data.append(Data([0x12, 0x34, 0xFF, 0x00, 0x56])) // entropy-coded data with a stuffed byte
        data.append(Data([0xFF, 0xD9]))
        return data
    }

    private func xmpChunk(_ packet: String) -> Data {
        PNGChunks.chunk(type: "iTXt", payload: Data("XML:com.adobe.xmp".utf8) + Data([0, 0, 0, 0, 0]) + Data(packet.utf8))
    }

    private let c2paPayload = Data("jumb....jumdc2pa....c2pa.actions digitalSourceType http://cv.iptc.org/newscodes/digitalsourcetype/trainedAlgorithmicMedia".utf8)

    // MARK: Detection

    func testDetectsContainers() {
        XCTAssertEqual(ImageContainer.detect(png()), .png)
        XCTAssertEqual(ImageContainer.detect(jpeg()), .jpeg)
        XCTAssertEqual(ImageContainer.detect(Data("RIFF\0\0\0\0WEBPVP8 ".utf8)), .webp)
        XCTAssertEqual(ImageContainer.detect(Data([0x47, 0x49, 0x46])), .other)
        XCTAssertEqual(ImageContainer.png.mimeType, "image/png")
    }

    func testPlainFilesCarryNoProvenance() {
        for data in [png(), jpeg()] {
            let inspection = ProvenanceInspector.inspect(data)
            XCTAssertNil(inspection.xmp); XCTAssertFalse(inspection.hasC2PA); XCTAssertFalse(inspection.declaresAI)
        }
    }

    func testReadsDigitalSourceTypeInAllXMPForms() {
        let element = XMPPacket.aiGenerated(creatorTool: "GenStation")
        let resource = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:ext="http://iptc.org/std/Iptc4xmpExt/2008-02-29/">
        <ext:DigitalSourceType rdf:resource="\(DigitalSourceType.trainedAlgorithmicMedia)"/></rdf:Description></rdf:RDF></x:xmpmeta>
        """
        let attribute = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:Iptc4xmpExt="http://iptc.org/std/Iptc4xmpExt/2008-02-29/"
          Iptc4xmpExt:DigitalSourceType="\(DigitalSourceType.compositeWithTrainedAlgorithmicMedia)"/></rdf:RDF></x:xmpmeta>
        """
        XCTAssertEqual(XMPPacket.digitalSourceType(in: element), DigitalSourceType.trainedAlgorithmicMedia)
        XCTAssertEqual(XMPPacket.digitalSourceType(in: resource), DigitalSourceType.trainedAlgorithmicMedia)
        XCTAssertEqual(XMPPacket.digitalSourceType(in: attribute), DigitalSourceType.compositeWithTrainedAlgorithmicMedia)
        // Same local name in another namespace is not the IPTC field.
        let wrongNS = element.replacingOccurrences(of: DigitalSourceType.namespace, with: "http://example.com/other/")
        XCTAssertNil(XMPPacket.digitalSourceType(in: wrongNS))
    }

    func testInspectsXMPAndC2PAInPNG() {
        let labelled = png(extraBeforeIDAT: [xmpChunk(XMPPacket.aiGenerated(creatorTool: nil))])
        XCTAssertTrue(ProvenanceInspector.inspect(labelled).hasAILabel)
        let signed = png(extraBeforeIDAT: [PNGChunks.chunk(type: "caBX", payload: c2paPayload)])
        let inspection = ProvenanceInspector.inspect(signed)
        XCTAssertTrue(inspection.hasC2PA); XCTAssertTrue(inspection.c2paDeclaresAI)
        XCTAssertFalse(inspection.hasAILabel); XCTAssertTrue(inspection.declaresAI)
    }

    func testInspectsXMPAndC2PAInJPEG() {
        let xmp = segment(0xE1, Data("http://ns.adobe.com/xap/1.0/\0".utf8) + Data(XMPPacket.aiGenerated(creatorTool: "x").utf8))
        XCTAssertTrue(ProvenanceInspector.inspect(jpeg(app: [xmp])).hasAILabel)
        let c2pa = segment(0xEB, Data("JP".utf8) + Data([0, 1, 0, 0, 0, 1]) + c2paPayload)
        let inspection = ProvenanceInspector.inspect(jpeg(app: [c2pa]))
        XCTAssertTrue(inspection.hasC2PA); XCTAssertTrue(inspection.c2paDeclaresAI)
    }

    // MARK: Writing

    func testEmbedsLabelInPNGKeepingOtherChunks() throws {
        let original = png(extraBeforeIDAT: [PNGChunks.chunk(type: "tEXt", payload: Data("Comment\0hello".utf8))])
        let out = try XCTUnwrap(XMPEmbedder.embed(XMPPacket.aiGenerated(creatorTool: "GenStation • gpt-image"), into: original))
        let chunks = try XCTUnwrap(PNGChunks.parse(out)).map(\.type)
        XCTAssertEqual(chunks, ["IHDR", "tEXt", "iTXt", "IDAT", "IEND"])
        let inspection = ProvenanceInspector.inspect(out)
        XCTAssertEqual(inspection.digitalSourceType, DigitalSourceType.trainedAlgorithmicMedia)
        XCTAssertTrue(inspection.xmp?.contains("GenStation • gpt-image") == true)
        // Pixel data untouched.
        let idat = { (d: Data) in PNGChunks.parse(d)!.first { $0.type == "IDAT" }!.dataRange }
        XCTAssertEqual(original[idat(original)], out[idat(out)])
        // CRC is valid for the inserted chunk.
        let itxt = try XCTUnwrap(PNGChunks.parse(out)?.first { $0.type == "iTXt" })
        XCTAssertEqual(out.readUInt32BE(at: itxt.dataRange.upperBound), CRC32.checksum(out[(itxt.dataRange.lowerBound - 4)..<itxt.dataRange.upperBound]))
    }

    func testCRCMatchesReferenceValue() {
        XCTAssertEqual(CRC32.checksum(Data("IEND".utf8)), 0xAE42_6082)
    }

    func testEmbedReplacesExistingXMPInsteadOfDuplicating() throws {
        let other = XMPPacket.aiGenerated(creatorTool: "old").replacingOccurrences(of: "trainedAlgorithmicMedia", with: "digitalCapture")
        let out = try XCTUnwrap(XMPEmbedder.embed(XMPPacket.aiGenerated(creatorTool: "new"), into: png(extraBeforeIDAT: [xmpChunk(other)])))
        XCTAssertEqual(PNGChunks.parse(out)?.filter { $0.type == "iTXt" }.count, 1)
        XCTAssertTrue(ProvenanceInspector.inspect(out).hasAILabel)
    }

    func testEmbedsLabelInJPEGAfterAPPSegmentsKeepingScanData() throws {
        let exif = segment(0xE1, Data("Exif\0\0MM".utf8))
        let original = jpeg(app: [exif])
        let out = try XCTUnwrap(XMPEmbedder.embed(XMPPacket.aiGenerated(creatorTool: nil), into: original))
        let markers = try XCTUnwrap(JPEGSegments.parse(out)).map(\.marker)
        XCTAssertEqual(markers, [0xE0, 0xE1, 0xE1, 0xDB, 0xDA])
        XCTAssertTrue(ProvenanceInspector.inspect(out).hasAILabel)
        XCTAssertTrue(out.suffix(7) == original.suffix(7)) // entropy data and EOI unchanged
        XCTAssertEqual(out.count - original.count, 4 + 29 + XMPPacket.aiGenerated(creatorTool: nil).utf8.count)
        // Re-embedding replaces the packet rather than adding a second one.
        let twice = try XCTUnwrap(XMPEmbedder.embed(XMPPacket.aiGenerated(creatorTool: nil), into: out))
        XCTAssertEqual(twice, out)
    }

    func testEmbedRejectsUnsupportedOrOversizedInputs() {
        XCTAssertNil(XMPEmbedder.embed("x", into: Data("RIFF\0\0\0\0WEBP".utf8)))
        XCTAssertNil(XMPEmbedder.embed(String(repeating: "a", count: XMPEmbedder.maxJPEGPacketBytes + 1), into: jpeg()))
        var truncated = png(); truncated.removeLast(6)
        XCTAssertNil(XMPEmbedder.embed("x", into: truncated))
    }

    func testAddingLabelToExistingPacketKeepsItsProperties() throws {
        let existing = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Lighthouse</dc:title></rdf:Description>
        </rdf:RDF></x:xmpmeta>
        """
        let merged = try XCTUnwrap(XMPPacket.addingAILabel(to: existing))
        XCTAssertTrue(merged.contains("<dc:title>Lighthouse</dc:title>"))
        XCTAssertEqual(XMPPacket.digitalSourceType(in: merged), DigitalSourceType.trainedAlgorithmicMedia)
        let selfClosing = existing.replacingOccurrences(of: "><dc:title>Lighthouse</dc:title></rdf:Description>", with: " dc:format=\"image/png\"/>")
        XCTAssertEqual(XMPPacket.digitalSourceType(in: try XCTUnwrap(XMPPacket.addingAILabel(to: selfClosing))), DigitalSourceType.trainedAlgorithmicMedia)
        // An existing declaration (even a non-AI one) is never overwritten.
        let capture = XMPPacket.aiGenerated(creatorTool: nil, digitalSourceType: "http://cv.iptc.org/newscodes/digitalsourcetype/digitalCapture")
        XCTAssertEqual(XMPPacket.addingAILabel(to: capture), capture)
        XCTAssertNil(XMPPacket.addingAILabel(to: "<x:xmpmeta/>"))
    }

    func testCreatorToolIsEscaped() {
        let packet = XMPPacket.aiGenerated(creatorTool: "a<b>&\"c")
        XCTAssertTrue(packet.contains("a&lt;b&gt;&amp;&quot;c"))
        XCTAssertEqual(XMPPacket.digitalSourceType(in: packet), DigitalSourceType.trainedAlgorithmicMedia)
    }

    // MARK: Policy

    private let limits = UploadImageLimits(accepted: [.png, .jpeg], maxBytes: 1_000)

    func testPassesOriginalThroughWhenAcceptedAndSmallEnough() {
        XCTAssertEqual(UploadImagePolicy.plan(original: png(), limits: limits), .passThrough)
        XCTAssertEqual(UploadImagePolicy.plan(original: jpeg(), limits: limits, convertTo: .jpeg), .passThrough)
    }

    func testReencodesOnlyWhenNeeded() {
        XCTAssertEqual(UploadImagePolicy.plan(original: nil, limits: limits), .reencode(.noOriginal))
        XCTAssertEqual(UploadImagePolicy.plan(original: png(), limits: limits, resizeRequested: true), .reencode(.resizeRequested))
        XCTAssertEqual(UploadImagePolicy.plan(original: png(), limits: limits, convertTo: .jpeg), .reencode(.conversionRequested))
        XCTAssertEqual(UploadImagePolicy.plan(original: Data("RIFF\0\0\0\0WEBP".utf8), limits: limits), .reencode(.unsupportedFormat))
        XCTAssertEqual(UploadImagePolicy.plan(original: png(), limits: UploadImageLimits(accepted: [.png], maxBytes: 10)), .reencode(.tooLarge))
        // A camera photo's location must never reach the provider just because the format fits.
        XCTAssertEqual(UploadImagePolicy.plan(original: jpeg(), limits: limits, privacySensitiveMetadata: true), .reencode(.privacyMetadata))
    }

    func testTransparentPNGIsReencodedForProvidersThatRejectAlpha() {
        // Fixture IHDR is color type 6 (RGBA).
        let opaqueIHDR = { () -> Data in
            var d = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            d.append(PNGChunks.chunk(type: "IHDR", payload: Data([0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0])))
            d.append(PNGChunks.chunk(type: "IDAT", payload: Data([0x78, 0x9C, 0x63, 0x60, 0, 0, 0, 2, 0, 1])))
            d.append(PNGChunks.chunk(type: "IEND", payload: Data()))
            return d
        }()
        let wan = VideoFrameUploadLimits.limits(forModel: "alibaba/wan-3-0-video")
        XCTAssertTrue(PNGChunks.mayHaveTransparency(png()))
        XCTAssertFalse(PNGChunks.mayHaveTransparency(opaqueIHDR))
        XCTAssertEqual(UploadImagePolicy.plan(original: png(), limits: wan), .reencode(.unsupportedFormat))
        XCTAssertEqual(UploadImagePolicy.plan(original: opaqueIHDR, limits: wan), .passThrough)
        XCTAssertEqual(UploadImagePolicy.plan(original: png(), limits: VideoFrameUploadLimits.limits(forModel: "bytedance/seedance-2-5")), .passThrough)
    }

    func testVideoFrameLimitsFollowDocumentedProviderLimits() {
        let seedance = VideoFrameUploadLimits.limits(forModel: "bytedance/seedance-2-5")
        XCTAssertEqual(seedance.accepted, [.png, .jpeg, .webp])
        XCTAssertEqual(seedance.maxBytes, VideoFrameUploadLimits.requestSafetyCap)
        XCTAssertEqual(VideoFrameUploadLimits.limits(forModel: "google/veo-3.1-i2v").accepted, [.png, .jpeg])
        XCTAssertEqual(VideoFrameUploadLimits.limits(forModel: "kling-video/v3/standard/image-to-video").maxBytes, 10_000_000)
        XCTAssertLessThan(VideoFrameUploadLimits.limits(forModel: "minimax/h3-max").maxBytes, 20_000_000)
        XCTAssertEqual(VideoFrameUploadLimits.limits(forModel: GrokVideoClient.model).accepted, [.png, .jpeg, .webp])
        XCTAssertEqual(VideoFrameUploadLimits.limits(forModel: "unknown/model"), VideoFrameUploadLimits.conservative)
        // Every released image-to-video model has explicit limits rather than the fallback.
        for id in ReleaseModelPolicy.videoIDs where Catalog.model(for: id)?.isI2I == true {
            XCTAssertNotNil(VideoFrameUploadLimits.documented(forModel: id), id)
        }
        for id in ReleaseModelPolicy.videoIDs {
            XCTAssertLessThanOrEqual(VideoFrameUploadLimits.limits(forModel: id).maxBytes, VideoFrameUploadLimits.requestSafetyCap)
        }
    }

    func testLabelsOriginalsOnlyWhenKnownGeneratedAndSafe() {
        let plain = ProvenanceInspector.inspect(png())
        XCTAssertTrue(UploadImagePolicy.shouldLabelOriginal(plain, knownGenerated: true, markSetting: true))
        XCTAssertFalse(UploadImagePolicy.shouldLabelOriginal(plain, knownGenerated: true, markSetting: false))
        XCTAssertFalse(UploadImagePolicy.shouldLabelOriginal(plain, knownGenerated: false, markSetting: true))
        // Writing into a C2PA-signed file would break its hash binding.
        let signed = ProvenanceInspector.inspect(png(extraBeforeIDAT: [PNGChunks.chunk(type: "caBX", payload: c2paPayload)]))
        XCTAssertFalse(UploadImagePolicy.shouldLabelOriginal(signed, knownGenerated: true, markSetting: true))
        let labelled = ProvenanceInspector.inspect(png(extraBeforeIDAT: [xmpChunk(XMPPacket.aiGenerated(creatorTool: nil))]))
        XCTAssertFalse(UploadImagePolicy.shouldLabelOriginal(labelled, knownGenerated: true, markSetting: true))
    }

    func testReencodeCarriesDeclaredLabelRegardlessOfSetting() {
        let signed = ProvenanceInspector.inspect(png(extraBeforeIDAT: [PNGChunks.chunk(type: "caBX", payload: c2paPayload)]))
        XCTAssertTrue(UploadImagePolicy.shouldLabelReencode(signed, knownGenerated: false, markSetting: false))
        let plain = ProvenanceInspector.inspect(jpeg())
        XCTAssertFalse(UploadImagePolicy.shouldLabelReencode(plain, knownGenerated: false, markSetting: true))
        XCTAssertFalse(UploadImagePolicy.shouldLabelReencode(plain, knownGenerated: true, markSetting: false))
        XCTAssertTrue(UploadImagePolicy.shouldLabelReencode(plain, knownGenerated: true, markSetting: true))
    }

    func testMetadataPolicyDropsOnlyPrivacyAndStaleGeometryTags() {
        let p = ProvenanceMetadataPolicy.self
        for (ns, name) in [(p.exif, "GPSLatitude"), (p.exif, "GPSLongitude"), (p.exifEX, "BodySerialNumber"), (p.exifEX, "LensSerialNumber"),
                           (p.exifEX, "CameraOwnerName"), (p.aux, "SerialNumber"), (p.aux, "OwnerName"), (p.exif, "MakerNote"),
                           (p.tiff, "Orientation"), (p.exif, "PixelXDimension")] {
            XCTAssertFalse(p.keeps(namespace: ns, name: name), name)
        }
        for (ns, name) in [(DigitalSourceType.namespace, "DigitalSourceType"), ("http://ns.adobe.com/xap/1.0/", "CreatorTool"),
                           ("http://purl.org/dc/elements/1.1/", "description"), (p.exif, "DateTimeOriginal"), (p.tiff, "Make"), (p.exif, "UserComment")] {
            XCTAssertTrue(p.keeps(namespace: ns, name: name), name)
        }
    }

    func testPrivacySensitiveTagsAreExactlyTheDroppedPrivacyTags() {
        let p = ProvenanceMetadataPolicy.self
        XCTAssertTrue(p.isPrivacySensitive(namespace: p.exif, name: "GPSAltitude"))
        XCTAssertTrue(p.isPrivacySensitive(namespace: p.aux, name: "SerialNumber"))
        XCTAssertTrue(p.isPrivacySensitive(namespace: p.exif, name: "MakerNote"))
        // Geometry tags are dropped on re-encode but don't block passing the original through.
        XCTAssertFalse(p.isPrivacySensitive(namespace: p.tiff, name: "Orientation"))
        XCTAssertFalse(p.keeps(namespace: p.tiff, name: "Orientation"))
        XCTAssertFalse(p.isPrivacySensitive(namespace: DigitalSourceType.namespace, name: "DigitalSourceType"))
    }

    func testReportSummariesAreHonestAboutC2PA() {
        let kept = UploadProvenanceReport(originalBytes: true, reencodeReason: nil, label: .none, sourceHadC2PA: true)
        XCTAssertEqual(kept.summary, "Original file, unchanged; no IPTC AI-generated label; C2PA manifest kept.")
        let lost = UploadProvenanceReport(originalBytes: false, reencodeReason: .tooLarge, label: .carriedIntoCopy, sourceHadC2PA: true)
        XCTAssertTrue(lost.summary.contains("C2PA manifest lost"))
        XCTAssertTrue(lost.summary.contains("carried into the copy"))
        let added = UploadProvenanceReport(originalBytes: true, reencodeReason: nil, label: .addedToOriginal, sourceHadC2PA: false)
        XCTAssertEqual(added.summary, "Original file with an AI-generated label added.")
    }
}

final class AgentVideoActiveJobMessageTests: XCTestCase {
    func testNamesTheActiveJobAndRequest() {
        let message = AgentVideoJob.activeConflictMessage(jobID: "video-1F2E", requestID: "seedance-lighthouse-1", status: "awaiting_approval")
        XCTAssertTrue(message.contains("job_id video-1F2E"))
        XCTAssertTrue(message.contains("request_id seedance-lighthouse-1"))
        XCTAssertTrue(message.contains("status awaiting_approval"))
        XCTAssertTrue(message.contains("get_job_status"))
        // Redaction used on MCP errors must not hide the identifiers.
        XCTAssertEqual(ProviderFailure.redact(message), message)
    }

    func testFallsBackWhenTheActiveJobIsUnknown() {
        let message = AgentVideoJob.activeConflictMessage(jobID: nil, requestID: nil, status: nil)
        XCTAssertTrue(message.hasPrefix("An agent video generation is already active."))
    }

    func testJobProvenanceRoundTripsAndOldLedgersStillDecode() throws {
        let item = HistoryItem(prompt: "p", date: Date(timeIntervalSince1970: 0))
        XCTAssertFalse(String(data: try JSONEncoder().encode(item), encoding: .utf8)!.contains("inputProvenance"))
        var labelled = item
        labelled.inputProvenance = ["Original file, unchanged; C2PA manifest kept."]
        let decoded = try JSONDecoder().decode(HistoryItem.self, from: JSONEncoder().encode(labelled))
        XCTAssertEqual(decoded.inputProvenance, labelled.inputProvenance)
    }
}
