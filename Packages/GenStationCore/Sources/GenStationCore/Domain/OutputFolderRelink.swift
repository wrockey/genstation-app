// The output folder can move, disappear or be re-created while GenStation is closed. History
// stores absolute file paths, so the app must notice, ask the user where the folder is now, and
// point the existing history entries at the files found there — never drop or reset history.

import Foundation

/// What launch found about the output folder, compared with where it was last known to be.
public enum OutputFolderStatus: Equatable, Sendable {
    case available
    /// The folder can't be found, or it exists but this app can no longer open it (for example
    /// a folder copied back to its old path: the old bookmark's access does not carry over).
    /// `expectedPath` is where it was last known to be, when known.
    case unavailable(expectedPath: String?)
    /// The bookmark followed the folder to a new path (it was moved or renamed).
    case moved(from: String, to: String)

    /// - Parameters:
    ///   - recordedPath: the folder's path when it was last chosen or confirmed, if recorded.
    ///   - resolvedPath: where the stored bookmark resolves now, or `nil` if it doesn't resolve.
    ///   - isAccessible: whether the resolved folder can actually be listed.
    public static func evaluate(recordedPath: String?,
                                resolvedPath: String?,
                                isAccessible: Bool) -> OutputFolderStatus {
        guard let resolvedPath, isAccessible else {
            return .unavailable(expectedPath: recordedPath ?? resolvedPath)
        }
        if let recordedPath, !OutputFolderPath.same(recordedPath, resolvedPath) {
            return .moved(from: recordedPath, to: resolvedPath)
        }
        return .available
    }
}

/// Points history entries at a folder's new location.
public enum HistoryRelink {
    public struct Result: Equatable, Sendable {
        public let entries: [HistoryEntry]
        public let relinkedCount: Int
    }

    /// Rewrites `imagePath` for every item that lives inside `oldFolder`, whose file is missing,
    /// and whose file exists at the same relative path inside `newFolder`. Everything else —
    /// entries, folders, order, ids and items whose files still exist — is left untouched.
    public static func relink(_ entries: [HistoryEntry],
                              from oldFolder: String,
                              to newFolder: String,
                              fileExists: (String) -> Bool) -> Result {
        guard !OutputFolderPath.same(oldFolder, newFolder) else {
            return Result(entries: entries, relinkedCount: 0)
        }
        let target = OutputFolderPath.normalized(newFolder)
        var count = 0

        func walk(_ entries: [HistoryEntry]) -> [HistoryEntry] {
            entries.map { entry in
                switch entry {
                case .item(var item):
                    guard let path = item.imagePath,
                          let relative = OutputFolderPath.relativePath(of: path, inside: oldFolder),
                          !fileExists(path) else { return entry }
                    let candidate = target + "/" + relative
                    guard fileExists(candidate) else { return entry }
                    item.imagePath = candidate
                    count += 1
                    return .item(item)
                case .folder(var folder):
                    folder.children = walk(folder.children)
                    return .folder(folder)
                }
            }
        }

        let updated = walk(entries)
        return Result(entries: count == 0 ? entries : updated, relinkedCount: count)
    }
}

/// Path comparison for folders the user picks. Case-insensitive, because the default macOS and
/// iOS volumes are, and a folder copied back as "output" must still match "Output".
enum OutputFolderPath {
    static func normalized(_ path: String) -> String {
        var standardized = (path as NSString).standardizingPath
        while standardized.count > 1 && standardized.hasSuffix("/") {
            standardized.removeLast()
        }
        return standardized
    }

    static func same(_ lhs: String, _ rhs: String) -> Bool {
        normalized(lhs).caseInsensitiveCompare(normalized(rhs)) == .orderedSame
    }

    /// The part of `path` below `folder`, or `nil` when `path` is not strictly inside it.
    static func relativePath(of path: String, inside folder: String) -> String? {
        let base = normalized(folder) + "/"
        let file = normalized(path)
        guard let range = file.range(of: base, options: [.anchored, .caseInsensitive]),
              range.upperBound < file.endIndex else { return nil }
        return String(file[range.upperBound...])
    }
}
