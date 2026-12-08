import SwiftUI
import GenStationCore

struct HistoryRecoveryActions: View {
    let item: HistoryItem
    @EnvironmentObject var appState: AppState
    @State private var relocationMessage: String?
    private var action: JobRecovery.Action {
        JobRecovery.action(assetURL: item.videoUrl ?? item.sourceAssetURL,
            fileExists: item.fileExists(appState: appState), jobID: item.jobId,
            pollingEndpoint: item.pollingEndpoint, status: item.status, hasSubmission: JobQueue.canRetry(item))
    }
    private var fallbackPlan: FallbackOriginalRecovery.Plan {
        FallbackOriginalRelocator.plan(for: item, appState: appState)
    }
    var body: some View {
        let plan = fallbackPlan
        VStack(alignment: .leading, spacing: 4) {
            if let location = item.fallbackLocation(appState: appState) {
                FallbackLocationLabel(location: location)
            }
            HStack {
                switch plan {
                case .move:
                    Button("Move to Output Folder") { relocate() }
                        .help("Moves the original from \(item.fallbackLocation(appState: appState) == .temporary ? "the temporary location" : "Downloads") into your output folder. No new generation.")
                case .redownloadByPolling, .redownloadFromURL:
                    Button("Re-download") { relocate() }
                        .help("Downloads the existing provider result into your output folder with GET requests only. No new generation or charge.")
                case .chooseOutputFolder:
                    Button("Choose Output Folder…") { appState.presentedModal = .outputFolderSetup }
                        .help("The output folder is missing or inaccessible. Choose it, then move this original.")
                case .unavailable, .none:
                    // A fallback original can't be fetched again: fall through to the usual actions.
                    standardActions
                }
                if plan == .move || plan == .redownloadByPolling || plan == .redownloadFromURL || plan == .chooseOutputFolder,
                   JobQueue.canRetry(item), item.status?.isInProgress != true {
                    Menu("More") {
                        Button("Generate again…") { appState.presentedModal = .jobs; appState.jobQueue.retry(item) }
                    }
                }
            }
            if let relocationMessage {
                Text(relocationMessage).font(.caption).foregroundStyle(.secondary)
            }
        }.disabled(appState.jobQueue.activeJob(forHistoryItem: item.id) != nil)
    }

    @ViewBuilder private var standardActions: some View {
        switch action {
        case .download:
            Button("Download again") { appState.jobQueue.redownload(item) }
        case .checkStatus:
            Button("Check status") { Task { await appState.jobQueue.resumePendingJobs([item]) } }
        case .generateAgain:
            Button("Generate again…") { appState.presentedModal = .jobs; appState.jobQueue.retry(item) }
        case .none: EmptyView()
        }
        if (action == .checkStatus || action == .download) && JobQueue.canRetry(item) && item.status?.isInProgress != true {
            Menu("More") {
                Button("Generate again…") { appState.presentedModal = .jobs; appState.jobQueue.retry(item) }
                Button("Provider settings") { appState.presentedModal = .apiKeySetup }
            }
        }
    }

    private func relocate() {
        do {
            switch try FallbackOriginalRelocator.relocate(item, appState: appState) {
            case .moved(let path): relocationMessage = "Moved to \((path as NSString).lastPathComponent) in your output folder."
            case .downloading: relocationMessage = "Downloading the existing result into your output folder…"
            }
        } catch {
            relocationMessage = error.localizedDescription
        }
    }
}

/// Marks an original that is not in the output folder.
struct FallbackLocationLabel: View {
    let location: OriginalFallbackLocation
    var body: some View {
        Label(location.label, systemImage: location == .temporary ? "exclamationmark.triangle" : "arrow.down.circle")
            .font(.caption)
            .foregroundStyle(location == .temporary ? Color.orange : Color.secondary)
            .help(location == .temporary
                  ? "The output folder and Downloads were unavailable, so this original is in the app's temporary folder, which the system may clear. Move it to your output folder."
                  : "The output folder was unavailable, so this original was saved to Downloads.")
            .accessibilityLabel(location.label)
    }
}
