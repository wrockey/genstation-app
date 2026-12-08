// OutputFolderRecovery.swift
//
// What happens when the output folder moves, disappears or can no longer be opened. History
// stores absolute paths, so the app keeps every entry, asks the user where the folder is now,
// and points the entries at the files it finds there (`HistoryRelink`, GenStationCore).

import Foundation
import SwiftUI
import GenStationCore

/// A notice about the output folder, shown as an alert by `ContentView`.
struct OutputFolderNotice: Identifiable, Equatable {
    enum Kind: Equatable {
        /// The folder can't be found or opened. `expectedPath` is where it was last known to be.
        case unavailable(expectedPath: String?)
        /// The folder was followed to a new path, and `relinkableCount` history items were found there.
        case moved(from: String, to: String, relinkableCount: Int)
        /// History items were pointed at a newly chosen folder.
        case relinked(count: Int, folder: String)
    }

    let id = UUID()
    let kind: Kind

    var title: String {
        switch kind {
        case .unavailable: return "Output Folder Not Found"
        case .moved: return "Output Folder Moved"
        case .relinked: return "History Updated"
        }
    }

    var message: String {
        switch kind {
        case .unavailable(let path):
            let location = path.map { " at\n\($0)" } ?? ""
            return """
            GenStation can't find or open your output folder\(location).

            Your history is kept. Its images and videos will show again once you choose the folder \
            at its current location. You can also choose a different folder for new files.
            """
        case .moved(let from, let to, let count):
            return """
            Your output folder moved from
            \(from)
            to
            \(to)

            \(count) history \(count == 1 ? "item was" : "items were") found there. Update history to use the new location?
            """
        case .relinked(let count, let folder):
            return "\(count) history \(count == 1 ? "item now points" : "items now point") to files in\n\(folder)"
        }
    }
}

/// The output folder's path when it was last chosen or confirmed at launch. Compared with where
/// the bookmark resolves to tell a moved folder from a missing one, and used as the old location
/// when history is relinked after the user picks a folder.
enum OutputFolderRecord {
    private static let key = "outputDirRecordedPath"

    static var path: String? {
        get { AppStorageContext.defaults.string(forKey: key) }
        set { AppStorageContext.defaults.set(newValue, forKey: key) }
    }

    /// The path a bookmark was made for, read without resolving it — covers bookmarks saved
    /// before the path was recorded separately.
    static func path(inBookmark data: Data) -> String? {
        URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: data)?.path
    }

    /// Whether the folder can actually be listed — `fileExists` alone reports a re-created folder
    /// that the old bookmark no longer grants access to as fine.
    static func isAccessible(_ url: URL) -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil
    }
}

extension AppState {
    /// Call after the user picks an output folder (and its bookmark is saved), from any picker.
    /// Points history items whose files are missing at the same files in the new folder, then
    /// records the new folder. Items whose files still exist are never changed.
    func outputFolderChosen(_ url: URL) {
        let previous = OutputFolderRecord.path
        OutputFolderRecord.path = url.path
        guard let previous else { return }
        historyState.whenLoaded { [weak self] in
            guard let self else { return }
            let count = self.relinkHistory(from: previous, to: url)
            if count > 0 {
                self.ui.outputFolderNotice = OutputFolderNotice(kind: .relinked(count: count, folder: url.path))
            }
        }
    }

    /// Accepts a folder the bookmark followed to a new path: relinks history and records it.
    func acceptMovedOutputFolder(from old: String, to newURL: URL) {
        OutputFolderRecord.path = newURL.path
        historyState.whenLoaded { [weak self] in
            guard let self else { return }
            let count = self.relinkHistory(from: old, to: newURL)
            if count > 0 {
                self.ui.outputFolderNotice = OutputFolderNotice(kind: .relinked(count: count, folder: newURL.path))
            }
        }
    }

    /// How many history items `relinkHistory(from:to:)` would update. Requires loaded history.
    func relinkableHistoryCount(from old: String, to newURL: URL) -> Int {
        withAccess(to: newURL) {
            HistoryRelink.relink(historyState.history, from: old, to: newURL.path,
                                 fileExists: { FileManager.default.fileExists(atPath: $0) }).relinkedCount
        }
    }

    @discardableResult
    private func relinkHistory(from old: String, to newURL: URL) -> Int {
        guard historyState.isLoaded else { return 0 }
        let result = withAccess(to: newURL) {
            HistoryRelink.relink(historyState.history, from: old, to: newURL.path,
                                 fileExists: { FileManager.default.fileExists(atPath: $0) })
        }
        if result.relinkedCount > 0 {
            historyState.history = result.entries  // didSet saves
            Log.info("Output folder: relinked \(result.relinkedCount) history item(s)")
        }
        return result.relinkedCount
    }

    private func withAccess<T>(to url: URL, _ body: () -> T) -> T {
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        return body()
    }
}

/// The alert for `UIState.outputFolderNotice`. A separate modifier because `ContentView`'s body is
/// already at the limit of what the compiler can type-check in one expression.
private struct OutputFolderNoticeAlert: ViewModifier {
    @ObservedObject var appState: AppState
    let chooseFolder: () -> Void

    func body(content: Content) -> some View {
        content.alert(appState.ui.outputFolderNotice?.title ?? "", isPresented: isPresented,
                      presenting: appState.ui.outputFolderNotice) { notice in
            buttons(for: notice)
        } message: { notice in
            Text(notice.message)
        }
    }

    private var isPresented: Binding<Bool> {
        Binding(get: { appState.ui.outputFolderNotice != nil },
                set: { if !$0 { appState.ui.outputFolderNotice = nil } })
    }

    @ViewBuilder
    private func buttons(for notice: OutputFolderNotice) -> some View {
        switch notice.kind {
        case .unavailable:
            Button("Choose Folder…", action: chooseFolder)
            Button("Not Now", role: .cancel) {}
        case .moved(let from, _, _):
            Button("Update History") {
                if let url = appState.settings.outputDirectory {
                    appState.acceptMovedOutputFolder(from: from, to: url)
                }
            }
            Button("Choose Folder…", action: chooseFolder)
            Button("Not Now", role: .cancel) {}
        case .relinked:
            Button("OK", role: .cancel) {}
        }
    }
}

extension View {
    func outputFolderNoticeAlert(appState: AppState, chooseFolder: @escaping () -> Void) -> some View {
        modifier(OutputFolderNoticeAlert(appState: appState, chooseFolder: chooseFolder))
    }
}
