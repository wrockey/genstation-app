import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

// Provenance labels on images GenStation uploads to providers.
//
// Two kinds of label can travel with an AI-generated image:
// - an XMP packet carrying IPTC `Iptc4xmpExt:DigitalSourceType`
//   (`trainedAlgorithmicMedia` for generated media). It is plain metadata and can be
//   copied into a re-encoded file.
// - a C2PA manifest (OpenAI GPT Image originals carry one). It is cryptographically bound
//   to the original bytes, so any re-encode, and even inserting another chunk into the
//   file, invalidates it. It only survives when the original bytes are uploaded unchanged.
//
// Everything here is byte-level and pure: no ImageIO, no re-encoding.

/// Image container detected from magic bytes.
public enum ImageContainer: String, Sendable, Equatable, CaseIterable {
    case png, jpeg, webp, other

    public static func detect(_ data: Data) -> ImageContainer {
        let b = [UInt8](data.prefix(12))
        if b.count >= 8, b[0..<8] == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] { return .png }
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return .jpeg }
        if b.count >= 12, b[0..<4] == [0x52, 0x49, 0x46, 0x46], b[8..<12] == [0x57, 0x45, 0x42, 0x50] { return .webp }
        return .other
    }

    public var mimeType: String? {
        switch self {
        case .png: return "image/png"
        case .jpeg: return "image/jpeg"
        case .webp: return "image/webp"
        case .other: return nil
        }
    }
}

public enum DigitalSourceType {
    public static let namespace = "http://iptc.org/std/Iptc4xmpExt/2008-02-29/"
    public static let trainedAlgorithmicMedia = "http://cv.iptc.org/newscodes/digitalsourcetype/trainedAlgorithmicMedia"
    public static let compositeWithTrainedAlgorithmicMedia = "http://cv.iptc.org/newscodes/digitalsourcetype/compositeWithTrainedAlgorithmicMedia"
    /// Values that declare generative-AI involvement.
    public static let generativeAI: Set<String> = [trainedAlgorithmicMedia, compositeWithTrainedAlgorithmicMedia]
}

/// What provenance an image file carries, read without decoding pixels.
public struct ProvenanceInspection: Equatable, Sendable {
    public var container: ImageContainer
    /// The first standard XMP packet, when readable.
    public var xmp: String?
    /// `Iptc4xmpExt:DigitalSourceType` from that packet.
    public var digitalSourceType: String?
    public var hasC2PA: Bool
    /// The C2PA manifest bytes name `trainedAlgorithmicMedia` (its CBOR strings are plain UTF-8).
    /// Not a signature check: it only tells us what the manifest claims.
    public var c2paDeclaresAI: Bool

    public var hasAILabel: Bool { digitalSourceType.map(DigitalSourceType.generativeAI.contains) ?? false }
    /// Either label says the image is AI-generated.
    public var declaresAI: Bool { hasAILabel || c2paDeclaresAI }

    public init(container: ImageContainer, xmp: String? = nil, digitalSourceType: String? = nil, hasC2PA: Bool = false, c2paDeclaresAI: Bool = false) {
        self.container = container; self.xmp = xmp; self.digitalSourceType = digitalSourceType
        self.hasC2PA = hasC2PA; self.c2paDeclaresAI = c2paDeclaresAI
    }
}

public enum ProvenanceInspector {
    static let xmpJPEGSignature = Data("http://ns.adobe.com/xap/1.0/\0".utf8)
    static let pngXMPKeyword = Data("XML:com.adobe.xmp".utf8)
    private static let aiMarker = Data("trainedAlgorithmicMedia".utf8)

    public static func inspect(_ data: Data) -> ProvenanceInspection {
        let container = ImageContainer.detect(data)
        var result = ProvenanceInspection(container: container)
        func c2pa(_ payload: Data) {
            result.hasC2PA = true
            if payload.range(of: aiMarker) != nil { result.c2paDeclaresAI = true }
        }
        func xmp(_ text: String?) {
            guard result.xmp == nil, let text else { return }
            result.xmp = text
            result.digitalSourceType = XMPPacket.digitalSourceType(in: text)
        }
        switch container {
        case .png:
            for chunk in PNGChunks.parse(data) ?? [] {
                if chunk.type == "caBX" { c2pa(data[chunk.dataRange]) }
                if chunk.type == "iTXt" { xmp(PNGChunks.xmpText(fromITXt: data[chunk.dataRange])) }
            }
        case .jpeg:
            for segment in JPEGSegments.parse(data) ?? [] {
                let payload = data[segment.payloadRange]
                if segment.marker == 0xE1, payload.starts(with: xmpJPEGSignature) {
                    xmp(String(data: payload.dropFirst(xmpJPEGSignature.count), encoding: .utf8))
                }
                // C2PA in JPEG: APP11 JUMBF boxes ("JP" common identifier) labelled c2pa.
                if segment.marker == 0xEB, payload.starts(with: Data("JP".utf8)), payload.range(of: Data("c2pa".utf8)) != nil { c2pa(payload) }
            }
        case .webp:
            for chunk in WebPChunks.parse(data) ?? [] {
                if chunk.fourCC == "XMP " { xmp(String(data: data[chunk.dataRange], encoding: .utf8)) }
                if chunk.fourCC == "C2PA" { c2pa(data[chunk.dataRange]) }
            }
        case .other:
            break
        }
        return result
    }
}

// MARK: - XMP packets

public enum XMPPacket {
    /// A minimal packet declaring the image AI-generated.
    public static func aiGenerated(creatorTool: String?, digitalSourceType: String = DigitalSourceType.trainedAlgorithmicMedia) -> String {
        let tool = creatorTool.map { "\n   <xmp:CreatorTool>\(escape($0))</xmp:CreatorTool>" } ?? ""
        return """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:Iptc4xmpExt="\(DigitalSourceType.namespace)"
            xmlns:xmp="http://ns.adobe.com/xap/1.0/">
           <Iptc4xmpExt:DigitalSourceType>\(escape(digitalSourceType))</Iptc4xmpExt:DigitalSourceType>\(tool)
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
    }

    /// Adds the AI DigitalSourceType to an existing packet, keeping everything else in it.
    /// Returns the packet unchanged when it already declares a DigitalSourceType (an existing
    /// declaration is never overwritten), and nil when the packet has no rdf:Description to extend.
    public static func addingAILabel(to packet: String, digitalSourceType: String = DigitalSourceType.trainedAlgorithmicMedia) -> String? {
        if Self.digitalSourceType(in: packet) != nil { return packet }
        guard let open = packet.range(of: "<rdf:Description") else { return nil }
        guard let close = packet.range(of: ">", range: open.upperBound..<packet.endIndex) else { return nil }
        let selfClosing = packet[packet.index(before: close.lowerBound)] == "/"
        let tagEnd = selfClosing ? packet.index(before: close.lowerBound) : close.lowerBound
        let attributes = packet[open.upperBound..<tagEnd]
        // Bind our own prefix only if the document doesn't already bind it to the IPTC namespace.
        let prefixBound = attributes.contains("xmlns:Iptc4xmpExt=")
        if prefixBound, !attributes.contains("xmlns:Iptc4xmpExt=\"\(DigitalSourceType.namespace)\"") { return nil }
        let declaration = prefixBound ? "" : "\n    xmlns:Iptc4xmpExt=\"\(DigitalSourceType.namespace)\""
        let property = "\n   <Iptc4xmpExt:DigitalSourceType>\(escape(digitalSourceType))</Iptc4xmpExt:DigitalSourceType>"
        var result = String(packet[..<tagEnd]) + declaration + ">" + property
        result += selfClosing ? "\n  </rdf:Description>" + String(packet[close.upperBound...]) : String(packet[close.upperBound...])
        return Self.digitalSourceType(in: result) == digitalSourceType ? result : nil
    }

    /// `Iptc4xmpExt:DigitalSourceType` as element text, `rdf:resource`, or attribute form.
    public static func digitalSourceType(in packet: String) -> String? {
        // XMLParser rejects the leading BOM inside the processing instruction on some
        // platforms; the instruction carries nothing we need.
        let body = packet.replacingOccurrences(of: "\u{FEFF}", with: "")
        guard let data = body.data(using: .utf8) else { return nil }
        let delegate = DigitalSourceTypeFinder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.delegate = delegate
        _ = parser.parse()
        return delegate.value?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

private final class DigitalSourceTypeFinder: NSObject, XMLParserDelegate {
    var value: String?
    private var prefixes: [String: [String]] = [:]
    private var collecting = false
    private var text = ""
    private static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        prefixes[prefix, default: []].append(namespaceURI)
    }
    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        _ = prefixes[prefix]?.popLast()
    }
    private func resolve(_ qualified: String) -> (String?, String) {
        let parts = qualified.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return (nil, qualified) }
        return (prefixes[parts[0]]?.last, parts[1])
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        guard value == nil else { return }
        if namespaceURI == DigitalSourceType.namespace, elementName == "DigitalSourceType" {
            for (key, attribute) in attributes {
                let (ns, name) = resolve(key)
                if (ns == Self.rdf || ns == nil) && name == "resource" { value = attribute; return }
            }
            collecting = true; text = ""
            return
        }
        for (key, attribute) in attributes {
            let (ns, name) = resolve(key)
            if ns == DigitalSourceType.namespace, name == "DigitalSourceType" { value = attribute; return }
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if collecting { text += string } }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if collecting, namespaceURI == DigitalSourceType.namespace, elementName == "DigitalSourceType" {
            collecting = false
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { value = text }
        }
    }
}

// MARK: - Container walking

struct PNGChunk { let type: String; let range: Range<Int>; let dataRange: Range<Int> }

enum PNGChunks {
    /// Chunk list, or nil when the file is not a well-formed PNG chunk stream.
    static func parse(_ data: Data) -> [PNGChunk]? {
        guard ImageContainer.detect(data) == .png else { return nil }
        let base = data.startIndex
        var offset = 8
        var chunks: [PNGChunk] = []
        while offset + 12 <= data.count {
            let length = Int(data.readUInt32BE(at: base + offset))
            guard length <= data.count - offset - 12 else { return nil }
            let type = String(decoding: data[(base + offset + 4)..<(base + offset + 8)], as: UTF8.self)
            let start = base + offset + 8
            chunks.append(PNGChunk(type: type, range: (base + offset)..<(start + length + 4), dataRange: start..<(start + length)))
            offset += length + 12
            if type == "IEND" { return chunks }
        }
        return nil
    }

    /// The XMP text of an uncompressed `XML:com.adobe.xmp` iTXt chunk.
    static func xmpText(fromITXt payload: Data) -> String? {
        let bytes = [UInt8](payload)
        let keyword = [UInt8](ProvenanceInspector.pngXMPKeyword)
        guard bytes.count > keyword.count + 3, Array(bytes[0..<keyword.count]) == keyword, bytes[keyword.count] == 0 else { return nil }
        var i = keyword.count + 1
        guard bytes[i] == 0 else { return nil } // compressed XMP is not used in practice; treat as unreadable
        i += 2
        guard let langEnd = bytes[i...].firstIndex(of: 0) else { return nil }
        i = langEnd + 1
        guard i <= bytes.count, let translatedEnd = bytes[i...].firstIndex(of: 0) else { return nil }
        return String(bytes: bytes[(translatedEnd + 1)...], encoding: .utf8)
    }

    /// Alpha color type (4, 6) or a tRNS chunk. Unparseable files count as transparent.
    static func mayHaveTransparency(_ data: Data) -> Bool {
        guard let chunks = parse(data), let ihdr = chunks.first, ihdr.type == "IHDR", ihdr.dataRange.count >= 13 else { return true }
        let colorType = data[ihdr.dataRange.lowerBound + 9]
        return colorType == 4 || colorType == 6 || chunks.contains { $0.type == "tRNS" }
    }

    static func chunk(type: String, payload: Data) -> Data {
        var out = Data()
        out.appendUInt32BE(UInt32(payload.count))
        let typed = Data(type.utf8) + payload
        out.append(typed)
        out.appendUInt32BE(CRC32.checksum(typed))
        return out
    }
}

struct JPEGSegment { let marker: UInt8; let range: Range<Int>; let payloadRange: Range<Int> }

enum JPEGSegments {
    /// Marker segments before the first SOS (start of scan), or nil when malformed.
    static func parse(_ data: Data) -> [JPEGSegment]? {
        guard ImageContainer.detect(data) == .jpeg else { return nil }
        let base = data.startIndex
        var offset = 2
        var segments: [JPEGSegment] = []
        while offset + 4 <= data.count {
            guard data[base + offset] == 0xFF else { return nil }
            let marker = data[base + offset + 1]
            if marker == 0xFF { offset += 1; continue } // fill byte
            if marker == 0xD9 { return segments }       // EOI
            if (0xD0...0xD7).contains(marker) || marker == 0x01 { offset += 2; continue }
            let length = Int(data.readUInt16BE(at: base + offset + 2))
            guard length >= 2, offset + 2 + length <= data.count else { return nil }
            let start = base + offset
            segments.append(JPEGSegment(marker: marker, range: start..<(start + 2 + length), payloadRange: (start + 4)..<(start + 2 + length)))
            if marker == 0xDA { return segments } // entropy-coded data follows
            offset += 2 + length
        }
        return nil
    }
}

struct WebPChunk { let fourCC: String; let dataRange: Range<Int> }

enum WebPChunks {
    static func parse(_ data: Data) -> [WebPChunk]? {
        guard ImageContainer.detect(data) == .webp else { return nil }
        let base = data.startIndex
        var offset = 12
        var chunks: [WebPChunk] = []
        while offset + 8 <= data.count {
            let fourCC = String(decoding: data[(base + offset)..<(base + offset + 4)], as: UTF8.self)
            let size = Int(data.readUInt32LE(at: base + offset + 4))
            guard size <= data.count - offset - 8 else { return nil }
            chunks.append(WebPChunk(fourCC: fourCC, dataRange: (base + offset + 8)..<(base + offset + 8 + size)))
            offset += 8 + size + (size & 1)
        }
        return chunks
    }
}

// MARK: - Writing XMP without re-encoding

public enum XMPEmbedder {
    /// Largest XMP packet a single standard JPEG APP1 segment can hold.
    public static let maxJPEGPacketBytes = 65_533 - 29

    /// Returns `data` with its standard XMP replaced by `packet`; every other byte (pixels,
    /// EXIF, ICC, other chunks) is kept as is. PNG: an uncompressed iTXt chunk before the first
    /// IDAT. JPEG: an APP1 segment after the leading APP0/APP1 segments. Nil for other formats,
    /// malformed files, or a packet too large for one JPEG segment.
    ///
    /// Never call this on a file with a C2PA manifest: the manifest's hash binding covers these
    /// bytes, so the label would invalidate it.
    public static func embed(_ packet: String, into data: Data) -> Data? {
        let xmp = Data(packet.utf8)
        switch ImageContainer.detect(data) {
        case .png:
            guard let chunks = PNGChunks.parse(data), let idat = chunks.first(where: { $0.type == "IDAT" }) else { return nil }
            let payload = ProvenanceInspector.pngXMPKeyword + Data([0, 0, 0, 0, 0]) + xmp
            var out = Data(data.prefix(8))
            for chunk in chunks {
                if chunk.range == idat.range { out.append(PNGChunks.chunk(type: "iTXt", payload: payload)) }
                if chunk.type == "iTXt", data[chunk.dataRange].starts(with: ProvenanceInspector.pngXMPKeyword + Data([0])) { continue }
                out.append(data[chunk.range])
            }
            return out
        case .jpeg:
            guard xmp.count <= maxJPEGPacketBytes, let segments = JPEGSegments.parse(data) else { return nil }
            let payload = ProvenanceInspector.xmpJPEGSignature + xmp
            var segment = Data([0xFF, 0xE1])
            segment.appendUInt16BE(UInt16(payload.count + 2))
            segment.append(payload)
            let isXMP: (JPEGSegment) -> Bool = { $0.marker == 0xE1 && data[$0.payloadRange].starts(with: ProvenanceInspector.xmpJPEGSignature) }
            let leading = segments.prefix { [0xE0, 0xE1].contains($0.marker) }
            let insertAt = leading.last?.range.upperBound ?? (data.startIndex + 2)
            var out = Data(data.prefix(2))
            for s in segments where s.range.upperBound <= insertAt && !isXMP(s) { out.append(data[s.range]) }
            out.append(segment)
            var cursor = insertAt
            for s in segments where s.range.lowerBound >= insertAt {
                out.append(data[cursor..<s.range.lowerBound])
                if !isXMP(s) { out.append(data[s.range]) }
                cursor = s.range.upperBound
            }
            out.append(data[cursor..<data.endIndex])
            return out
        case .webp, .other:
            return nil
        }
    }
}

// MARK: - Upload policy

/// Documented input limits for one provider input slot.
public struct UploadImageLimits: Equatable, Sendable {
    public var accepted: Set<ImageContainer>
    /// Per-image limit on the uploaded file bytes (before base64).
    public var maxBytes: Int
    /// False for providers that reject PNGs with an alpha channel (Wan).
    public var allowsTransparentPNG: Bool
    public init(accepted: Set<ImageContainer>, maxBytes: Int, allowsTransparentPNG: Bool = true) {
        self.accepted = accepted; self.maxBytes = maxBytes; self.allowsTransparentPNG = allowsTransparentPNG
    }
}

public enum UploadEncodingPlan: Equatable, Sendable {
    case passThrough
    case reencode(Reason)

    public enum Reason: String, Equatable, Sendable {
        case noOriginal, unsupportedFormat, tooLarge, resizeRequested, conversionRequested, maskAlignment
        /// The upload path always sends one format (older non-frame paths).
        case uploadFormat
        /// The original holds location, device serial or owner metadata; it is never sent as is.
        case privacyMetadata
    }
}

public enum UploadImagePolicy {
    /// Upload the original bytes unchanged when the provider accepts their format and size,
    /// nothing asked for a resize or conversion, and the file holds no privacy-sensitive metadata
    /// (see `ProvenanceMetadataPolicy.isPrivacySensitive`); otherwise re-encode.
    public static func plan(original: Data?, limits: UploadImageLimits, resizeRequested: Bool = false,
                            convertTo requested: ImageContainer? = nil, privacySensitiveMetadata: Bool = false) -> UploadEncodingPlan {
        guard let original, !original.isEmpty else { return .reencode(.noOriginal) }
        if resizeRequested { return .reencode(.resizeRequested) }
        if privacySensitiveMetadata { return .reencode(.privacyMetadata) }
        let container = ImageContainer.detect(original)
        if let requested, requested != container { return .reencode(.conversionRequested) }
        guard limits.accepted.contains(container) else { return .reencode(.unsupportedFormat) }
        if container == .png, !limits.allowsTransparentPNG, PNGChunks.mayHaveTransparency(original) { return .reencode(.unsupportedFormat) }
        guard original.count <= limits.maxBytes else { return .reencode(.tooLarge) }
        return .passThrough
    }

    /// Whether to write the IPTC label into original bytes before passing them through.
    /// Never touches a file with a C2PA manifest (writing would break its hash binding) or one
    /// that already declares a DigitalSourceType.
    public static func shouldLabelOriginal(_ inspection: ProvenanceInspection, knownGenerated: Bool, markSetting: Bool) -> Bool {
        knownGenerated && markSetting && !inspection.hasC2PA && inspection.digitalSourceType == nil
            && [.png, .jpeg].contains(inspection.container)
    }

    /// Whether a re-encoded copy should carry the AI label: the source declared it (XMP or C2PA),
    /// or GenStation generated the source and the setting is on.
    public static func shouldLabelReencode(_ inspection: ProvenanceInspection, knownGenerated: Bool, markSetting: Bool) -> Bool {
        inspection.declaresAI || (knownGenerated && markSetting)
    }
}

/// Which metadata survives a re-encode. Privacy-sensitive EXIF (location, device serial numbers,
/// owner names, maker notes) is dropped; tags that describe the old pixel grid (orientation,
/// dimensions) are dropped because the re-encoded pixels are already upright and resized.
/// Everything else, including XMP provenance, is kept.
public enum ProvenanceMetadataPolicy {
    public static let exif = "http://ns.adobe.com/exif/1.0/"
    public static let exifEX = "http://cipa.jp/exif/1.0/"
    public static let aux = "http://ns.adobe.com/exif/1.0/aux/"
    public static let tiff = "http://ns.adobe.com/tiff/1.0/"

    public static func keeps(namespace: String, name: String) -> Bool {
        if isPrivacySensitive(namespace: namespace, name: name) { return false }
        switch namespace {
        case exif:
            return !["PixelXDimension", "PixelYDimension", "SubjectLocation", "SubjectArea"].contains(name)
        case tiff:
            return !["Orientation", "ImageWidth", "ImageLength"].contains(name)
        default:
            return true
        }
    }
}

extension ProvenanceMetadataPolicy {
    /// Location, device serial numbers, owner names and maker notes (which can hold serials).
    /// An original holding any of these is re-encoded rather than uploaded as is.
    public static func isPrivacySensitive(namespace: String, name: String) -> Bool {
        if name.localizedCaseInsensitiveContains("SerialNumber") || name.localizedCaseInsensitiveContains("OwnerName") { return true }
        switch namespace {
        case exif, exifEX: return name.hasPrefix("GPS") || name == "MakerNote"
        default: return false
        }
    }
}

/// What happened to provenance for one uploaded image, for approval dialogs and job records.
public struct UploadProvenanceReport: Equatable, Sendable, Codable {
    public enum Label: String, Codable, Sendable { case keptInOriginal, addedToOriginal, carriedIntoCopy, addedToCopy, none }
    public var originalBytes: Bool
    public var reencodeReason: String?
    public var label: Label
    /// The source had a C2PA manifest.
    public var sourceHadC2PA: Bool

    public init(originalBytes: Bool, reencodeReason: UploadEncodingPlan.Reason?, label: Label, sourceHadC2PA: Bool) {
        self.originalBytes = originalBytes; self.reencodeReason = reencodeReason?.rawValue
        self.label = label; self.sourceHadC2PA = sourceHadC2PA
    }

    public var summary: String {
        var parts: [String] = []
        if originalBytes {
            parts.append(label == .addedToOriginal ? "Original file with an AI-generated label added" : "Original file, unchanged")
        } else {
            let why: String
            switch UploadEncodingPlan.Reason(rawValue: reencodeReason ?? "") {
            case .tooLarge: why = "over the provider's size limit"
            case .unsupportedFormat: why = "format not accepted by the provider"
            case .resizeRequested: why = "downscale setting"
            case .conversionRequested: why = "JPEG conversion setting"
            case .maskAlignment: why = "mask alignment"
            case .uploadFormat: why = "this upload path sends JPEG"
            case .privacyMetadata: why = "the original holds location or device metadata"
            case .noOriginal, nil: why = "no original file"
            }
            parts.append("Re-encoded copy (\(why)); location and device serial numbers removed")
        }
        switch label {
        case .keptInOriginal: parts.append("AI-generated label (IPTC DigitalSourceType) kept")
        case .addedToOriginal: break
        case .carriedIntoCopy: parts.append("AI-generated label (IPTC DigitalSourceType) carried into the copy")
        case .addedToCopy: parts.append("AI-generated label (IPTC DigitalSourceType) written into the copy")
        case .none: parts.append("no IPTC AI-generated label")
        }
        if sourceHadC2PA { parts.append(originalBytes ? "C2PA manifest kept" : "C2PA manifest lost (it cannot survive re-encoding)") }
        return parts.joined(separator: "; ") + "."
    }
}

// MARK: - Byte helpers

extension Data {
    func readUInt32BE(at i: Int) -> UInt32 { self[i..<(i + 4)].reduce(0) { $0 << 8 | UInt32($1) } }
    func readUInt16BE(at i: Int) -> UInt16 { UInt16(self[i]) << 8 | UInt16(self[i + 1]) }
    func readUInt32LE(at i: Int) -> UInt32 { self[i..<(i + 4)].reversed().reduce(0) { $0 << 8 | UInt32($1) } }
    mutating func appendUInt32BE(_ v: UInt32) { append(contentsOf: [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]) }
    mutating func appendUInt16BE(_ v: UInt16) { append(contentsOf: [UInt8(v >> 8), UInt8(v & 0xFF)]) }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n in
        (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }
    static func checksum(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
    }
}
