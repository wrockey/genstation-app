//  ImageProcessor.swift
#if os(iOS)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif
import ImageIO // Required for CGImageSource/Destination APIs
import UniformTypeIdentifiers
import GenStationCore



// No need for duplicated typealias or platformPngData extension—they're in PlatformAbstractions.swift

/// Bytes ready for a provider upload plus what happened to their provenance metadata.
struct PreparedUpload {
    let data: Data
    let mimeType: String
    let report: UploadProvenanceReport
}

/// Legacy tuple form used by upload paths that don't report provenance.
func processImageForUpload(image: PlatformImage, originalData: Data? = nil, format: String = "jpeg", isBase64: Bool = false, convertToJPG: Bool = false, scale50Percent: Bool = false, generatedBy: String? = nil, markGenerated: Bool = false) -> (data: Data, mimeType: String)? {
    prepareImageForUpload(image: image, originalData: originalData, format: format, isBase64: isBase64, convertToJPG: convertToJPG,
                          scale50Percent: scale50Percent, generatedBy: generatedBy, markGenerated: markGenerated)
        .map { ($0.data, $0.mimeType) }
}

/// Prepares an input image for upload.
///
/// - `passThroughLimits`: when set (video frames), the original bytes are uploaded unchanged if the
///   provider accepts their format and size and no downscale/conversion applies, so XMP labels and
///   C2PA manifests reach the provider. When nil, the older per-path format rule applies (PNG
///   originals pass through only for PNG uploads).
/// - `generatedBy`: creator tool when GenStation itself generated the image (a library item).
///   With `markGenerated`, such images get an IPTC `DigitalSourceType = trainedAlgorithmicMedia`
///   label written in — never into a file with a C2PA manifest or an existing DigitalSourceType.
///
/// Re-encoded copies keep the source's metadata as XMP minus location, device serial numbers,
/// owner names and maker notes, and keep (or add, when known) the AI label. C2PA cannot survive a
/// re-encode; the report says so.
func prepareImageForUpload(image: PlatformImage, originalData: Data? = nil, format: String = "jpeg", isBase64: Bool = false,
                           convertToJPG: Bool = false, scale50Percent: Bool = false, passThroughLimits: UploadImageLimits? = nil,
                           generatedBy: String? = nil, markGenerated: Bool = false) -> PreparedUpload? {
    let inspection = originalData.map(ProvenanceInspector.inspect) ?? ProvenanceInspection(container: .other)
    let known = generatedBy != nil
    var useFormat = format.lowercased()
    var quality: CGFloat = 0.6  // Default
    let scale = isBase64 && scale50Percent
    if isBase64 && convertToJPG {
        useFormat = "jpeg"
        quality = 0.8  // Higher for base64 to balance size/quality
    }

    let plan: UploadEncodingPlan
    if let limits = passThroughLimits {
        plan = UploadImagePolicy.plan(original: originalData, limits: limits, resizeRequested: scale,
                                      convertTo: isBase64 && convertToJPG ? .jpeg : nil,
                                      privacySensitiveMetadata: originalData.map(hasPrivacySensitiveMetadata) ?? false)
    } else if useFormat == "png", let orig = originalData, isPNGData(orig) {
        plan = .passThrough // Passthrough original PNG data to preserve metadata/chunks
    } else {
        plan = .reencode(originalData == nil ? .noOriginal : scale ? .resizeRequested : (isBase64 && convertToJPG) ? .conversionRequested : .uploadFormat)
    }

    if case .passThrough = plan, let original = originalData {
        let mime = inspection.container.mimeType ?? "image/png"
        // No XMP yet → a fresh packet. Existing XMP → extend it; if that fails, leave the file alone
        // rather than replace someone else's metadata (the double optional makes `??` not apply).
        if UploadImagePolicy.shouldLabelOriginal(inspection, knownGenerated: known, markSetting: markGenerated),
           let packet = inspection.xmp.map({ XMPPacket.addingAILabel(to: $0) }) ?? XMPPacket.aiGenerated(creatorTool: generatedBy),
           let labelled = XMPEmbedder.embed(packet, into: original),
           labelled.count <= (passThroughLimits?.maxBytes ?? Int.max),
           ProvenanceInspector.inspect(labelled).hasAILabel {
            return PreparedUpload(data: labelled, mimeType: mime,
                                  report: UploadProvenanceReport(originalBytes: true, reencodeReason: nil, label: .addedToOriginal, sourceHadC2PA: false))
        }
        return PreparedUpload(data: original, mimeType: mime,
                              report: UploadProvenanceReport(originalBytes: true, reencodeReason: nil,
                                                             label: inspection.hasAILabel ? .keptInOriginal : .none, sourceHadC2PA: inspection.hasC2PA))
    }
    let reason: UploadEncodingPlan.Reason? = { if case .reencode(let r) = plan { return r }; return nil }()
    // A frame that can't go as is (format, size, privacy) is sent as JPEG: accepted by every
    // video provider and the smallest copy.
    if passThroughLimits != nil, [.unsupportedFormat, .tooLarge, .privacyMetadata].contains(reason) { useFormat = "jpeg" }

    var processedImage = image
    if scale {
        let newSize = CGSize(width: image.platformSize.width * 0.5, height: image.platformSize.height * 0.5)
        #if os(macOS)
        let resized = NSImage(size: newSize, flipped: false, drawingHandler: { _ in
            image.draw(in: NSRect(origin: .zero, size: newSize))
            return true
        })
        processedImage = resized
        #elseif os(iOS)
        UIGraphicsBeginImageContextWithOptions(newSize, false, 0.0)
        image.draw(in: CGRect(origin: .zero, size: newSize))
        if let resized = UIGraphicsGetImageFromCurrentImageContext() {
            processedImage = resized
        } else {
            UIGraphicsEndImageContext()
            return nil
        }
        UIGraphicsEndImageContext()
        #endif
    }

    let ext = useFormat == "jpeg" ? "jpg" : "png"
    let mime = useFormat == "jpeg" ? "image/jpeg" : "image/png"
    guard let imageData = processedImage.platformData(forType: ext, compressionQuality: quality) else { return nil }
    // Start from a copy with no metadata, then add back only what may travel.
    let stripped = stripExif(from: imageData) ?? imageData
    let wantsLabel = UploadImagePolicy.shouldLabelReencode(inspection, knownGenerated: known, markSetting: markGenerated)
    var output = stripped
    if let packet = carriedXMP(from: originalData, addLabel: wantsLabel, creatorTool: generatedBy),
       let embedded = XMPEmbedder.embed(packet, into: stripped) {
        output = embedded
    }
    if wantsLabel, inspection.digitalSourceType == nil, !ProvenanceInspector.inspect(output).hasAILabel,
       let embedded = XMPEmbedder.embed(XMPPacket.aiGenerated(creatorTool: generatedBy), into: stripped) {
        output = embedded // carried packet was unusable; keep at least the label
    }
    let label: UploadProvenanceReport.Label = ProvenanceInspector.inspect(output).hasAILabel
        ? (inspection.declaresAI ? .carriedIntoCopy : .addedToCopy) : .none
    return PreparedUpload(data: output, mimeType: mime,
                          report: UploadProvenanceReport(originalBytes: false, reencodeReason: reason, label: label, sourceHadC2PA: inspection.hasC2PA))
}

/// Whether ImageIO sees location, serial or owner metadata (EXIF, TIFF, maker notes or XMP).
private func hasPrivacySensitiveMetadata(_ data: Data) -> Bool {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return true }
    if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
       properties[kCGImagePropertyGPSDictionary as String] != nil || properties[kCGImagePropertyMakerAppleDictionary as String] != nil {
        return true
    }
    guard let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else { return false }
    var sensitive = false
    CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { _, tag in
        let namespace = CGImageMetadataTagCopyNamespace(tag) as String? ?? ""
        let name = CGImageMetadataTagCopyName(tag) as String? ?? ""
        if ProvenanceMetadataPolicy.isPrivacySensitive(namespace: namespace, name: name) { sensitive = true; return false }
        return true
    }
    return sensitive
}

/// The source's XMP view of its metadata (XMP plus EXIF/TIFF/IPTC as ImageIO maps them), with
/// privacy-sensitive and stale-geometry tags removed and, when asked, the AI label added.
/// Nil when nothing is left to carry.
private func carriedXMP(from original: Data?, addLabel: Bool, creatorTool: String?) -> String? {
    let metadata: CGMutableImageMetadata
    if let original, let source = CGImageSourceCreateWithData(original as CFData, nil),
       let existing = CGImageSourceCopyMetadataAtIndex(source, 0, nil), let copy = CGImageMetadataCreateMutableCopy(existing) {
        metadata = copy
        var removals: [String] = []
        CGImageMetadataEnumerateTagsUsingBlock(existing, nil, nil) { path, tag in
            let namespace = CGImageMetadataTagCopyNamespace(tag) as String? ?? ""
            let name = CGImageMetadataTagCopyName(tag) as String? ?? ""
            if !ProvenanceMetadataPolicy.keeps(namespace: namespace, name: name) { removals.append(path as String) }
            return true
        }
        for path in removals { CGImageMetadataRemoveTagWithPath(metadata, nil, path as CFString) }
    } else {
        metadata = CGImageMetadataCreateMutable()
    }
    let dstPath = "\(kCGImageMetadataPrefixIPTCExtension):DigitalSourceType" as CFString
    if addLabel, CGImageMetadataCopyTagWithPath(metadata, nil, dstPath) == nil {
        CGImageMetadataRegisterNamespaceForPrefix(metadata, kCGImageMetadataNamespaceIPTCExtension, kCGImageMetadataPrefixIPTCExtension, nil)
        CGImageMetadataSetValueWithPath(metadata, nil, dstPath, DigitalSourceType.trainedAlgorithmicMedia as CFString)
        let toolPath = "\(kCGImageMetadataPrefixXMPBasic):CreatorTool" as CFString
        if let creatorTool, CGImageMetadataCopyTagWithPath(metadata, nil, toolPath) == nil {
            CGImageMetadataSetValueWithPath(metadata, nil, toolPath, creatorTool as CFString)
        }
    }
    guard let tags = CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag], !tags.isEmpty,
          let xmp = CGImageMetadataCreateXMPData(metadata, nil) else { return nil }
    return String(data: xmp as Data, encoding: .utf8)
}

private func stripExif(from imageData: Data) -> Data? {
    guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
          let type = CGImageSourceGetType(source) else {
        return nil
    }
    let mutableData = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(mutableData as CFMutableData, type, 1, nil) else {
        return nil
    }
    CGImageDestinationAddImageFromSource(destination, source, 0, nil) // Copies without metadata
    guard CGImageDestinationFinalize(destination) else { return nil }
    return mutableData as Data
}
// In ImageProcessor.swift (add at the end; replace any prior PNG function)

/// Returns true if data is JPEG (checks signature).
func isJPEGData(_ data: Data) -> Bool {
    guard data.count >= 2 else { return false }
    return data[0] == 0xFF && data[1] == 0xD8
}

/// Converts image data to JPEG (if not already) and adds an EXIF UserComment (e.g., "[prompt]\n[creator]"), preserving compatible metadata.
/// Returns JPEG data with EXIF on success; nil on failure.
/// Truncates prompt to maxTotalLength chars (with "..." if needed); set high for no effective limit.
func addCommentToJPEG(inputData: Data, prompt: String, creator: String, quality: CGFloat = 0.95, maxTotalLength: Int = 255) -> Data? {
    guard let source = CGImageSourceCreateWithData(inputData as CFData, nil) else {
        return nil
    }
    
    let count = CGImageSourceGetCount(source)
    guard count > 0 else {
        return nil
    }
    
    let destinationData = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(destinationData as CFMutableData, UTType.jpeg.identifier as CFString, count, nil)
    else {
        return nil
    }
    
    // Truncate prompt to fit total limit (reserve space for "\n" + creator)
    let reserved = 1 + creator.count  // "\n" + creator
    let maxPromptLen = maxTotalLength - reserved
    let truncatedPrompt = (prompt.count > maxPromptLen) ? String(prompt.prefix(max(0, maxPromptLen - 3))) + "..." : prompt
    let comment = "\(truncatedPrompt)\n\(creator)"  // Eliminated "Prompt: " for space
    
    for i in 0..<count {
        // Copy existing properties (preserves compatible metadata)
        var mutableProps = (CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [String: Any]) ?? [:]
        
        // Add/update EXIF dictionary with UserComment
        var exifDict = mutableProps[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        exifDict[kCGImagePropertyExifUserComment as String] = comment
        mutableProps[kCGImagePropertyExifDictionary as String] = exifDict
        
        // Set JPEG compression quality
        let destOptions = [kCGImageDestinationMergeMetadata: true as CFBoolean, kCGImageDestinationImageMaxPixelSize: 0 as CFNumber, kCGImageDestinationLossyCompressionQuality: quality as CFNumber] as CFDictionary
        
        // Add image with updated props
        CGImageDestinationAddImageFromSource(destination, source, i, mutableProps as CFDictionary)
        CGImageDestinationSetProperties(destination, destOptions)
    }
    
    guard CGImageDestinationFinalize(destination) else { return nil }
    return destinationData as Data
}

/// Adds an EXIF UserComment to PNG data, preserving the PNG format losslessly.
/// Returns PNG data with EXIF on success; nil on failure.
func addCommentToPNG(inputData: Data, prompt: String, creator: String, maxTotalLength: Int = 255) -> Data? {
    guard let source = CGImageSourceCreateWithData(inputData as CFData, nil) else {
        return nil
    }

    let count = CGImageSourceGetCount(source)
    guard count > 0 else {
        return nil
    }

    let destinationData = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(destinationData as CFMutableData, UTType.png.identifier as CFString, count, nil)
    else {
        return nil
    }

    let reserved = 1 + creator.count
    let maxPromptLen = maxTotalLength - reserved
    let truncatedPrompt = (prompt.count > maxPromptLen) ? String(prompt.prefix(max(0, maxPromptLen - 3))) + "..." : prompt
    let comment = "\(truncatedPrompt)\n\(creator)"

    for i in 0..<count {
        var mutableProps = (CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [String: Any]) ?? [:]
        var exifDict = mutableProps[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        exifDict[kCGImagePropertyExifUserComment as String] = comment
        mutableProps[kCGImagePropertyExifDictionary as String] = exifDict

        CGImageDestinationAddImageFromSource(destination, source, i, mutableProps as CFDictionary)
    }

    guard CGImageDestinationFinalize(destination) else { return nil }
    return destinationData as Data
}

/// Detects image format from data magic bytes. Returns file extension.
func detectImageFormat(_ data: Data) -> String {
    if isJPEGData(data) { return "jpg" }
    if isPNGData(data) { return "png" }
    // WebP: "RIFF" + 4 bytes + "WEBP"
    if data.count >= 12 && data[0] == 0x52 && data[1] == 0x49 && data[2] == 0x46 && data[3] == 0x46
        && data[8] == 0x57 && data[9] == 0x45 && data[10] == 0x42 && data[11] == 0x50 {
        return "webp"
    }
    // TIFF: "II" (little-endian) or "MM" (big-endian)
    if data.count >= 4 && ((data[0] == 0x49 && data[1] == 0x49) || (data[0] == 0x4D && data[1] == 0x4D)) {
        return "tiff"
    }
    return "unknown"
}
