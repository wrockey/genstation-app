import Foundation

/// Documented first/last-frame input limits per video model, used to decide whether a frame can
/// be uploaded as its original file (keeping XMP labels and C2PA manifests).
///
/// Sources, checked November 23, 2026 (AIML API pages, with upstream vendor docs where AIML is
/// silent): Seedance (BytePlus ModelArk) < 30 MB, jpeg/png/webp/bmp/tiff/gif; Veo 3.1 (Google
/// Cloud) jpeg/png, 20 MB; Kling 3.0 jpg/png, 10 MB on the legacy API (50 MB on the new one; AIML
/// doesn't say which it calls); Kling 4.0 jpg/png, 30 MB; MiniMax H3 Max (AIML) jpg/png, 20 MB;
/// Wan 3.0 (Alibaba) jpeg/png without transparency/bmp/webp, 20 MB; xAI Grok Imagine Video
/// jpeg/png/webp, size not documented.
///
/// Per-image size is additionally capped at 20 MB: frames travel base64-encoded in one JSON body
/// (upstream Seedance and MiniMax bodies are limited to 64 MB), and a first plus last frame at the
/// documented 30 MB would exceed that. Formats are limited to the ones every documented path
/// accepts as data URIs (no BMP/TIFF/GIF/HEIC).
public enum VideoFrameUploadLimits {
    public static let requestSafetyCap = 20_000_000
    /// Used for models without documented limits: the formats and size every model accepts.
    public static let conservative = UploadImageLimits(accepted: [.png, .jpeg], maxBytes: 10_000_000)

    public static func limits(forModel id: String) -> UploadImageLimits { documented(forModel: id) ?? conservative }

    /// Limits from the model's documentation, or nil when GenStation has none on record.
    public static func documented(forModel id: String) -> UploadImageLimits? {
        let id = Catalog.canonicalID(for: id) ?? id
        func cap(_ bytes: Int) -> Int { min(bytes, requestSafetyCap) }
        switch id {
        case "bytedance/seedance-2-5", "bytedance/seedance-2-0":
            return UploadImageLimits(accepted: [.png, .jpeg, .webp], maxBytes: cap(30_000_000 - 1))
        case "google/veo-3.1-i2v", "google/veo-3.1-i2v-fast":
            return UploadImageLimits(accepted: [.png, .jpeg], maxBytes: cap(20_000_000))
        case "kling-video/v3/standard/image-to-video":
            return UploadImageLimits(accepted: [.png, .jpeg], maxBytes: cap(10_000_000))
        case "kling-video/v4/image-to-video":
            return UploadImageLimits(accepted: [.png, .jpeg], maxBytes: cap(30_000_000))
        case "minimax/h3-max":
            return UploadImageLimits(accepted: [.png, .jpeg], maxBytes: cap(20_000_000) - 1)
        case "alibaba/wan-3-0-video":
            return UploadImageLimits(accepted: [.png, .jpeg, .webp], maxBytes: cap(20_000_000), allowsTransparentPNG: false)
        case GrokVideoClient.model, "grok-imagine-video":
            // xAI documents formats but no size limit.
            return UploadImageLimits(accepted: [.png, .jpeg, .webp], maxBytes: conservative.maxBytes)
        default:
            return nil
        }
    }
}
