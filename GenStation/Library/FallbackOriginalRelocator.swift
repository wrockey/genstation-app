import Foundation
import GenStationCore

/// Brings an original that was saved to Downloads or the temporary directory into the
/// output folder: moves the file when it still exists, otherwise re-downloads the existing
/// provider result with GET requests only. Never submits a generation or uploads inputs.
/// Shared by History, the Jobs panel and the MCP `recover_video_job` tool.
@MainActor
enum FallbackOriginalRelocator {
    enum Outcome: Equatable {
        case moved(path: String)
        case downloading
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func plan(for item: HistoryItem, appState: AppState) -> FallbackOriginalRecovery.Plan {
        FallbackOriginalRecovery.plan(
            location: item.fallbackLocation(appState: appState),
            originalExists: item.fileExists(appState: appState),
            outputFolderReady: outputFolderReady(appState),
            jobID: item.jobId, pollingEndpoint: item.pollingEndpoint,
            assetURL: item.videoUrl ?? item.sourceAssetURL,
            // Only video jobs have a poll path that returns a downloadable result.
            canPoll: item.task != .image && item.mode != .comfyUI,
            busy: appState.jobQueue.activeJob(forHistoryItem: item.id) != nil)
    }

    /// True when the configured output folder exists and is writable right now.
    static func outputFolderReady(_ appState: AppState) -> Bool {
        guard let directory = appState.settings.outputDirectory else { return false }
        let scoped = directory.startAccessingSecurityScopedResource()
        defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory)
            && isDirectory.boolValue && FileManager.default.isWritableFile(atPath: directory.path)
    }

    @discardableResult
    static func relocate(_ item: HistoryItem, appState: AppState) throws -> Outcome {
        switch plan(for: item, appState: appState) {
        case .none:
            throw Failure(message: item.fallbackLocation(appState: appState) == nil
                ? "This original is already in the output folder."
                : "A job for this item is already running.")
        case .chooseOutputFolder:
            throw Failure(message: "Choose an accessible output folder first. Nothing was moved or downloaded.")
        case .unavailable:
            throw Failure(message: "The fallback original is gone and the provider result can't be fetched again. No new generation was started.")
        case .move:
            guard let path = item.imagePath, let directory = appState.settings.outputDirectory else {
                throw Failure(message: "The output folder is unavailable. Nothing was moved.")
            }
            let scoped = directory.startAccessingSecurityScopedResource()
            defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
            let destination = try FallbackOriginalRecovery.move(URL(fileURLWithPath: path), into: directory)
            appState.historyState.updateItem(id: item.id) { saved in
                saved.imagePath = destination.path
                saved.originalFallback = nil
            }
            appState.historyState.saveHistory()
            return .moved(path: destination.path)
        case .redownloadByPolling:
            // GET the recorded provider job; on completion it downloads and saves into the
            // (now accessible) output folder, restamping the location.
            Task { await appState.jobQueue.resumePendingJobs([item]) }
            return .downloading
        case .redownloadFromURL:
            appState.jobQueue.redownload(item)
            return .downloading
        }
    }
}
