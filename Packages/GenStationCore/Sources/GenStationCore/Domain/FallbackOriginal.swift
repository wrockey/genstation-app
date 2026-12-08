import Foundation

/// Where a generation's original was saved when the output folder could not take it.
public enum OriginalFallbackLocation: String, Codable, Sendable, Equatable, CaseIterable {
    /// The user's Downloads folder, used because the configured output folder was missing or inaccessible.
    case downloads
    /// The app's temporary directory: the last resort after Downloads failed too. The system may purge it.
    case temporary

    public var label: String {
        switch self {
        case .downloads: return "Saved to Downloads"
        case .temporary: return "Saved to temporary location"
        }
    }
}

/// Directory spellings that identify fallback saves. Pass every form a saved path may use
/// (for example the sandbox container's `Downloads` symlink *and* its resolved target).
public struct FallbackRoots: Sendable, Equatable {
    public var temporary: [String]
    public var downloads: [String]

    public init(temporary: [String], downloads: [String]) {
        self.temporary = temporary
        self.downloads = downloads
    }

    /// Classifies a just-saved original. The temporary directory is never a chosen destination.
    /// Downloads is only a fallback when an output folder is configured; without one it is the
    /// normal destination.
    public func location(ofSavedPath path: String, outputFolderConfigured: Bool) -> OriginalFallbackLocation? {
        if Self.path(path, isInsideAnyOf: temporary) { return .temporary }
        if outputFolderConfigured, Self.path(path, isInsideAnyOf: downloads) { return .downloads }
        return nil
    }

    /// Component-aware prefix test: `/a/Downloads-old/x` is not inside `/a/Downloads`.
    public static func path(_ path: String, isInsideAnyOf roots: [String]) -> Bool {
        roots.contains { root in
            guard !root.isEmpty else { return false }
            let prefix = root.hasSuffix("/") ? root : root + "/"
            return path.hasPrefix(prefix)
        }
    }
}

extension HistoryItem {
    /// The recorded fallback location, or — for records written before the flag existed — a
    /// path inside the temporary directory. A legacy path in Downloads is not inferred: it was the
    /// normal destination when no output folder was configured. An original already inside
    /// `outputDirectory` (for example when Downloads itself is the output folder) is not a fallback.
    public func originalFallback(roots: FallbackRoots, outputDirectory: String? = nil) -> OriginalFallbackLocation? {
        guard let path = imagePath, !path.isEmpty else { return originalFallback }
        if let outputDirectory, FallbackRoots.path(path, isInsideAnyOf: [outputDirectory]) { return nil }
        if let originalFallback { return originalFallback }
        return FallbackRoots.path(path, isInsideAnyOf: roots.temporary) ? .temporary : nil
    }
}

/// Moves a fallback original into the output folder, or chooses a GET-only re-download of the
/// existing provider result. Never plans a new generation.
public enum FallbackOriginalRecovery {
    public enum Plan: Equatable, Sendable {
        /// Not in a fallback location, or a job for this item is already running.
        case none
        /// The output folder is not configured or not accessible; nothing may be moved or downloaded.
        case chooseOutputFolder
        /// The fallback original exists: move it into the output folder.
        case move
        /// The original is gone: GET the recorded provider job for a fresh result URL, then download.
        case redownloadByPolling
        /// The original is gone and no pollable job is recorded: GET the stored result URL.
        case redownloadFromURL
        /// The original is gone and the result cannot be fetched again.
        case unavailable
    }

    public static func plan(location: OriginalFallbackLocation?, originalExists: Bool, outputFolderReady: Bool,
                            jobID: String?, pollingEndpoint: String?, assetURL: String?,
                            canPoll: Bool, busy: Bool) -> Plan {
        guard location != nil, !busy else { return .none }
        guard outputFolderReady else { return .chooseOutputFolder }
        if originalExists { return .move }
        if canPoll, let jobID, !jobID.isEmpty, let pollingEndpoint,
           let url = URL(string: pollingEndpoint + jobID), url.scheme == "https", url.host?.isEmpty == false {
            return .redownloadByPolling
        }
        if let assetURL, let url = URL(string: assetURL), url.scheme == "https" || url.scheme == "http" {
            return .redownloadFromURL
        }
        return .unavailable
    }

    private static let numberedPrefixes = ["generated_media_", "generated_image_"]

    /// Picks a name in the destination folder without overwriting anything. Files that follow the
    /// app's `generated_media_N` / `generated_image_N` convention take the folder's next number
    /// (images count across png and jpg, as the app's saver does); other names get a `-N` suffix
    /// only when they collide.
    public static func destinationName(forSource name: String, existing: [String]) -> String {
        let source = name as NSString
        let ext = source.pathExtension
        let taken = Set(existing.map { $0.lowercased() })
        if let prefix = numberedPrefixes.first(where: { name.hasPrefix($0) }) {
            let family: Set<String> = prefix == "generated_image_" ? ["png", "jpg", "jpeg"] : [ext.lowercased()]
            let numbers = existing.compactMap { candidate -> Int? in
                let value = candidate as NSString
                guard candidate.hasPrefix(prefix), family.contains(value.pathExtension.lowercased()) else { return nil }
                return Int(value.deletingPathExtension.dropFirst(prefix.count))
            }
            var next = (numbers.max() ?? 0) + 1
            var candidate = "\(prefix)\(next).\(ext)"
            while taken.contains(candidate.lowercased()) { next += 1; candidate = "\(prefix)\(next).\(ext)" }
            return candidate
        }
        guard taken.contains(name.lowercased()) else { return name }
        let stem = source.deletingPathExtension
        var index = 2
        func candidate(_ index: Int) -> String { ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)" }
        while taken.contains(candidate(index).lowercased()) { index += 1 }
        return candidate(index)
    }

    public struct MoveError: LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// Moves a regular (non-symlink) file into `directory` under a non-colliding name and returns
    /// the new location. The caller holds any security scope the directory needs.
    @discardableResult
    public static func move(_ source: URL, into directory: URL, fileManager: FileManager = .default) throws -> URL {
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw MoveError(message: "The fallback original is not a regular file. Nothing was moved.")
        }
        let existing = try fileManager.contentsOfDirectory(atPath: directory.path)
        let destination = directory.appendingPathComponent(destinationName(forSource: source.lastPathComponent, existing: existing))
        // moveItem never replaces an existing file; a cross-volume move copies, then removes the source.
        try fileManager.moveItem(at: source, to: destination)
        return destination
    }
}
