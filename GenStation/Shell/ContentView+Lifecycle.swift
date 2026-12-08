//ContentView+Lifecycle.swift
import Foundation
import GenStationCore

extension ContentView {
    func performOnAppear() {
        // Wire the job queue to app state and the ContentView-coupled operations
        // (retry dialogs, media saving, recovered-video toast) before anything
        // can submit or resume a job.
        Task { @MainActor in
            appState.jobQueue.configure(appState: appState, bridge: JobQueueBridge(
                showRetryDialog: { message in await self.showRetryDialog(message: message) },
                saveGeneratedMedia: { data, prompt, modelUsed in
                    self.saveGeneratedMedia(data: data, prompt: prompt, mode: .aimlapi, modelUsed: modelUsed, isVideo: true)
                },
                saveRecoveredImage: { data, prompt, modelUsed, provider in
                    self.saveGeneratedImage(data: data, prompt: prompt, mode: provider, modelUsed: modelUsed)
                },
                detectVideoHasAudio: { path in await self.detectVideoHasAudio(at: path) },
                notifyRecovered: { message in
                    self.successMessage = message
                    self.showSuccessAlert = true
                }
            ))

            #if os(macOS)
            // Start the MCP server (WS-7) — agent access over the bundled
            // genstation-mcp helper. Idempotent; honors the Agent Access toggle.
            appState.mcpService.startIfEnabled(appState: appState, bridge: MCPBridge(
                saveAgentImage: { data, prompt, provider, model in
                    self.saveGeneratedImage(data: data, prompt: prompt, mode: provider, modelUsed: model)
                },
                saveImage: { data, prompt, modelUsed in
                    self.saveGeneratedImage(data: data, prompt: prompt, mode: .aimlapi, modelUsed: modelUsed)
                },
                saveWorkflowOutput: { data, prompt, isVideo, fileExtension in
                    self.saveGeneratedMedia(data: data, prompt: prompt, mode: .comfyUI, isVideo: isVideo, fileExtension: fileExtension)
                }
            ))
            #endif
        }

        // Heavy async loading (unchanged)
        Task {
            await loadHeavyResources()
        }
    }

    private func loadHeavyResources() async {
        // Resolve output directory bookmark FIRST so security scope is active
        // before history tries to load thumbnails
        let bookmarkData = AppStorageContext.defaults.data(forKey: "outputDirBookmark")
        Log.debug("iOS Bookmark: Found bookmark data: \(bookmarkData != nil), size: \(bookmarkData?.count ?? 0)")

        var outputFolderStatus: OutputFolderStatus = .available
        if let bookmarkData = bookmarkData {
            outputFolderStatus = await resolveOutputDirBookmark(bookmarkData: bookmarkData)
        } else {
            let output = AppStorageContext.current.outputDirectory
            do {
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                appState.settings.outputDirectory = output
            } catch {
                appState.errorItem = AlertError(message: "Choose an output folder in Settings to save generated media.", fullMessage: nil)
            }
        }

        // Now load history (thumbnails will need the security scope)
        appState.historyState.loadHistory()
        presentOutputFolderNotice(for: outputFolderStatus)
        appState.ui.loadCustomStyles()

        // Check for pending video jobs after history is loaded
        // (scenePhase .active may fire before history loads on cold launch)
        await MainActor.run {
            checkPendingVideoJobs()
        }

        if let bookmarkData = AppStorageContext.defaults.data(forKey: "comfyJSONBookmark") {
            await resolveComfyJSONBookmark(bookmarkData: bookmarkData)
        }

        if let bookmarkData = AppStorageContext.defaults.data(forKey: "batchFileBookmark") {
            await resolveBatchFileBookmark(bookmarkData: bookmarkData)
        }
    }

    /// Resolves the saved output folder and reports what launch found. Never deletes the stored
    /// bookmark: resolution failures can be transient (unmounted volume, signature change), and
    /// the user re-picking the folder overwrites it anyway.
    private func resolveOutputDirBookmark(bookmarkData: Data) async -> OutputFolderStatus {
        let recordedPath = OutputFolderRecord.path ?? OutputFolderRecord.path(inBookmark: bookmarkData)
#if os(macOS)
        let resolveOptions: URL.BookmarkResolutionOptions = [.withSecurityScope]
        let creationOptions: URL.BookmarkCreationOptions = [.withSecurityScope]
#else
        let resolveOptions: URL.BookmarkResolutionOptions = []
        let creationOptions: URL.BookmarkCreationOptions = []
#endif
        var isStale = false
        var resolvedURL: URL?
        do {
            resolvedURL = try URL(resolvingBookmarkData: bookmarkData, options: resolveOptions, bookmarkDataIsStale: &isStale)
        } catch {
            Log.debug("Output folder bookmark did not resolve: \(error.localizedDescription)")
        }

        var isAccessible = false
        if let url = resolvedURL {
            // Keep the scope active for the session (balanced when the folder changes or the
            // app quits). Then check the folder can really be listed: a folder re-created at the
            // old path exists, but the old bookmark grants no access to it.
            _ = url.startAccessingSecurityScopedResource()
            isAccessible = OutputFolderRecord.isAccessible(url)
            if isStale && isAccessible,
               let refreshed = try? url.bookmarkData(options: creationOptions, includingResourceValuesForKeys: nil, relativeTo: nil) {
                AppStorageContext.defaults.set(refreshed, forKey: "outputDirBookmark")
                Log.debug("Bookmark: stale, refreshed and re-saved")
            }
        }

        let status = OutputFolderStatus.evaluate(recordedPath: recordedPath,
                                                 resolvedPath: resolvedURL?.path,
                                                 isAccessible: isAccessible)
        Log.info("Output folder at launch: \(status)")
        switch status {
        case .available, .moved:
            appState.settings.outputDirectory = resolvedURL
            if case .available = status, let url = resolvedURL { OutputFolderRecord.path = url.path }
        case .unavailable(let expectedPath):
            // Keep pointing at the expected location, so a save still explains why it fell back
            // to Downloads, and Settings shows which folder is missing.
            if let expectedPath {
                appState.settings.outputDirectory = URL(fileURLWithPath: expectedPath, isDirectory: true)
                OutputFolderRecord.path = expectedPath
            }
        }
        return status
    }

    /// Shows the launch notice once history has loaded, so a moved folder can offer to relink it.
    private func presentOutputFolderNotice(for status: OutputFolderStatus) {
        switch status {
        case .available:
            return
        case .unavailable(let expectedPath):
            appState.ui.outputFolderNotice = OutputFolderNotice(kind: .unavailable(expectedPath: expectedPath))
        case .moved(let from, let to):
            let newURL = appState.settings.outputDirectory ?? URL(fileURLWithPath: to, isDirectory: true)
            appState.historyState.whenLoaded {
                let count = appState.relinkableHistoryCount(from: from, to: newURL)
                if count == 0 {
                    // Nothing in history depends on the old path: adopt the new one quietly.
                    OutputFolderRecord.path = newURL.path
                } else {
                    appState.ui.outputFolderNotice = OutputFolderNotice(kind: .moved(from: from, to: to, relinkableCount: count))
                }
            }
        }
    }

    private func resolveComfyJSONBookmark(bookmarkData: Data) async {
        var isStale = false
        do {
#if os(macOS)
            let resolveOptions: URL.BookmarkResolutionOptions = [.withSecurityScope]
#else
            let resolveOptions: URL.BookmarkResolutionOptions = []
#endif
            let resolvedURL = try URL(resolvingBookmarkData: bookmarkData, options: resolveOptions, bookmarkDataIsStale: &isStale)
            
            // Coordinate access for existence check and loading
            var coordError: NSError?
            var innerCoordError: Error?
            var json: [String: Any]?
            NSFileCoordinator().coordinate(readingItemAt: resolvedURL, options: [], error: &coordError) { coordinatedURL in
                if coordinatedURL.startAccessingSecurityScopedResource() {
                    defer { coordinatedURL.stopAccessingSecurityScopedResource() }
                    
                    do {
                        // Now check existence with scoped access active
                        if FileManager.default.fileExists(atPath: coordinatedURL.path) {
                            appState.settings.comfyJSONURL = coordinatedURL
                            appState.settings.comfyJSONPath = coordinatedURL.path
                            
                            // Check sync status (for iCloud/iOS)
                            let values = try coordinatedURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                            if let status = values.ubiquitousItemDownloadingStatus, status != .current {
                                try FileManager.default.startDownloadingUbiquitousItem(at: coordinatedURL)
                                innerCoordError = NSError(domain: "DownloadError", code: 0, userInfo: [NSLocalizedDescriptionKey: "File is downloading from provider—try again in a moment."])
                                return
                            }
                            
                            // Load and parse JSON (handle both JSON and PNG)
                            let ext = coordinatedURL.pathExtension.lowercased()
                            if ext == "json" {
                                let data = try Data(contentsOf: coordinatedURL)
                                json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                            } else if ext == "png" {
                                if let workflowStr = appState.generation.extractWorkflowFromPNG(url: coordinatedURL) {
                                    if let data = workflowStr.data(using: .utf8) {
                                        json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                                    } else {
                                        innerCoordError = NSError(domain: "ParseError", code: 0, userInfo: [NSLocalizedDescriptionKey: "Failed to convert workflow string to data."])
                                    }
                                } else {
                                    innerCoordError = NSError(domain: "ParseError", code: 0, userInfo: [NSLocalizedDescriptionKey: "No embedded ComfyUI workflow found in the PNG."])
                                }
                            } else {
                                innerCoordError = NSError(domain: "FileTypeError", code: 0, userInfo: [NSLocalizedDescriptionKey: "Unsupported file type."])
                            }
                            
                            guard let json = json else {
                                innerCoordError = NSError(domain: "ParseError", code: 0, userInfo: [NSLocalizedDescriptionKey: "Invalid workflow."])
                                return
                            }
                            
                            if json.isEmpty {
                                innerCoordError = NSError(domain: "ParseError", code: 0, userInfo: [NSLocalizedDescriptionKey: "Invalid or empty workflow."])
                                return
                            }
                            // The parsed workflow (`json`) is prepared after the coordinator
                            // block via the shared prepareWorkflow path so subgraph/group-node
                            // workflows are rejected (not silently truncated) and object_info is
                            // auto-fetched when missing — matching the import paths. (finding #8)
                        } else {
                            innerCoordError = NSError(domain: NSCocoaErrorDomain, code: 4, userInfo: [NSLocalizedDescriptionKey: "Resolved file does not exist at path: \(coordinatedURL.path)"])
                        }
                    } catch {
                        innerCoordError = error
                    }
                } else {
                    innerCoordError = NSError(domain: "AccessError", code: 0, userInfo: [NSLocalizedDescriptionKey: "Failed to start accessing security-scoped resource."])
                }
            }
            
            if let coordError = coordError {
                throw coordError
            }
            if let innerCoordError = innerCoordError {
                throw innerCoordError
            }
            
            if isStale {
#if os(macOS)
                let bookmarkOptions: URL.BookmarkCreationOptions = [.withSecurityScope]
#else
                let bookmarkOptions: URL.BookmarkCreationOptions = .minimalBookmark
#endif
                var refreshError: NSError?
                var innerRefreshError: Error?
                NSFileCoordinator().coordinate(readingItemAt: resolvedURL, options: [], error: &refreshError) { coordinatedURL in
                    let didStart = coordinatedURL.startAccessingSecurityScopedResource()
                    defer { if didStart { coordinatedURL.stopAccessingSecurityScopedResource() } }
                    do {
                        let newBookmarkData = try coordinatedURL.bookmarkData(options: bookmarkOptions, includingResourceValuesForKeys: nil, relativeTo: nil)
                        AppStorageContext.defaults.set(newBookmarkData, forKey: "comfyJSONBookmark")
                    } catch {
                        innerRefreshError = error
                    }
                }
                if let refreshError = refreshError {
                    Log.debug("Coordination error during refresh: \(refreshError)")
                }
                if let innerRefreshError = innerRefreshError {
                    Log.debug("Failed to refresh bookmark: \(innerRefreshError)")
                }
            }

            // Route the restored workflow through the same shared preparation as the import
            // paths: UI-format is converted (auto-fetching object_info when needed) and
            // subgraph / group-node workflows are rejected with a surfaced error instead of
            // being silently truncated. (finding #8)
            guard let rawWorkflow = json else { return }
            let serverURL = appState.settings.comfyServerURL
            appState.generation.workflowImportToken += 1
            let importToken = appState.generation.workflowImportToken
            do {
                let prepared = try await ComfyUIFormatConverter.prepareWorkflowFetchingObjectInfoIfNeeded(
                    json: rawWorkflow, serverURL: serverURL
                )
                guard importToken == appState.generation.workflowImportToken else {
                    Log.debug("Restore: workflow import superseded by a newer one; discarding result")
                    return
                }
                appState.generation.comfyWorkflow = prepared.workflow
                appState.generation.savedWorkflowID = nil
                appState.generation.processWorkflowForNodes(json: prepared.workflow)

                // Restore persisted selectedImageNodeIDs (filter to only valid node IDs)
                let validNodeIDs = Set(appState.generation.imageNodes.map { $0.id })
                if !validNodeIDs.isEmpty,
                   let persistedData = appState.settings.comfySelectedImageNodeIDsJSON.data(using: .utf8),
                   let persistedIDs = try? JSONDecoder().decode([String].self, from: persistedData) {
                    let restoredIDs = Set(persistedIDs).intersection(validNodeIDs)
                    if !restoredIDs.isEmpty {
                        appState.generation.selectedImageNodeIDs = restoredIDs
                        Log.debug("Restored \(restoredIDs.count) persisted image node selections")
                    }
                }
                if let error = appState.generation.workflowError {
                    self.errorItem = AlertError(message: error, fullMessage: nil)
                }
            } catch let prepError as ComfyUIFormatConverter.WorkflowPreparationError {
                guard importToken == appState.generation.workflowImportToken else { return }
                // Don't leave a truncated/half-loaded graph behind — clear it and surface the error.
                appState.generation.comfyWorkflow = nil
                appState.generation.savedWorkflowID = nil
                var message = prepError.errorDescription ?? "Failed to load workflow"
                if let remediation = prepError.remediation { message += "\n\n\(remediation)" }
                self.errorItem = AlertError(message: message, fullMessage: nil)
            } catch {
                guard importToken == appState.generation.workflowImportToken else { return }
                appState.generation.comfyWorkflow = nil
                appState.generation.savedWorkflowID = nil
                self.errorItem = AlertError(message: "Failed to load workflow: \(error.localizedDescription)", fullMessage: nil)
            }
        } catch let err as NSError {
            Log.debug("Bookmark resolution error: \(err.localizedDescription) (code: \(err.code), path: \(appState.settings.comfyJSONURL?.path ?? "none"))")
            let errorMsg: String
            if err.code == 4 {
                errorMsg = "ComfyUI JSON file not found or moved. Please reselect the file."
            } else {
                errorMsg = "Failed to resolve or access ComfyUI JSON: \(err.localizedDescription)"
            }
            DispatchQueue.main.async {
                self.errorItem = AlertError(message: errorMsg,  fullMessage: nil)
            }
            AppStorageContext.defaults.removeObject(forKey: "comfyJSONBookmark")
            appState.settings.comfyJSONURL = nil
            appState.settings.comfyJSONPath = ""
        }
    }

    private func resolveBatchFileBookmark(bookmarkData: Data) async {
        var isStale = false
        do {
#if os(macOS)
            let resolveOptions: URL.BookmarkResolutionOptions = [.withSecurityScope]
#else
            let resolveOptions: URL.BookmarkResolutionOptions = []
#endif
            let resolvedURL = try URL(resolvingBookmarkData: bookmarkData, options: resolveOptions, bookmarkDataIsStale: &isStale)
            
            var coordError: NSError?
            var innerCoordError: Error?
            NSFileCoordinator().coordinate(readingItemAt: resolvedURL, options: [], error: &coordError) { coordinatedURL in
                if coordinatedURL.startAccessingSecurityScopedResource() {
                    defer { coordinatedURL.stopAccessingSecurityScopedResource() }
                    
                    do {
                        if FileManager.default.fileExists(atPath: coordinatedURL.path) {
                            appState.batchFileURL = coordinatedURL
                            DispatchQueue.main.async {
                                appState.batchFilePath = coordinatedURL.path
                            }
                            
                            let values = try coordinatedURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                            if let status = values.ubiquitousItemDownloadingStatus, status != .current {
                                try FileManager.default.startDownloadingUbiquitousItem(at: coordinatedURL)
                                innerCoordError = NSError(domain: "DownloadError", code: 0, userInfo: [NSLocalizedDescriptionKey: "File is downloading—try again soon."])
                                return
                            }
                            
                            let text = try String(contentsOf: coordinatedURL)
                            appState.batchPrompts = text.components(separatedBy: .newlines)
                                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                .filter { !$0.isEmpty }
                        } else {
                            innerCoordError = NSError(domain: NSCocoaErrorDomain, code: 4, userInfo: [NSLocalizedDescriptionKey: "Resolved file does not exist at path: \(coordinatedURL.path)"])
                        }
                    } catch {
                        innerCoordError = error
                    }
                } else {
                    innerCoordError = NSError(domain: "AccessError", code: 0, userInfo: [NSLocalizedDescriptionKey: "Failed to start accessing security-scoped resource."])
                }
            }
            
            if let coordError = coordError {
                throw coordError
            }
            if let innerCoordError = innerCoordError {
                throw innerCoordError
            }
            
            if isStale {
#if os(macOS)
                let bookmarkOptions: URL.BookmarkCreationOptions = [.withSecurityScope]
#else
                let bookmarkOptions: URL.BookmarkCreationOptions = .minimalBookmark
#endif
                var refreshError: NSError?
                var innerRefreshError: Error?
                NSFileCoordinator().coordinate(readingItemAt: resolvedURL, options: [], error: &refreshError) { coordinatedURL in
                    let didStart = coordinatedURL.startAccessingSecurityScopedResource()
                    defer { if didStart { coordinatedURL.stopAccessingSecurityScopedResource() } }
                    do {
                        let newBookmarkData = try coordinatedURL.bookmarkData(options: bookmarkOptions, includingResourceValuesForKeys: nil, relativeTo: nil)
                        AppStorageContext.defaults.set(newBookmarkData, forKey: "batchFileBookmark")
                    } catch {
                        innerRefreshError = error
                    }
                }
                if let refreshError = refreshError {
                    Log.debug("Coordination error during refresh: \(refreshError)")
                }
                if let innerRefreshError = innerRefreshError {
                    Log.debug("Failed to refresh bookmark: \(innerRefreshError)")
                }
            }
        } catch let err as NSError {
            Log.debug("Bookmark resolution error for batch file: \(err.localizedDescription)")
            let errorMsg: String
            if err.code == 4 {
                errorMsg = "Batch file not found or moved. Please reselect the file."
            } else {
                errorMsg = "Failed to resolve or access batch file: \(err.localizedDescription)"
            }
            DispatchQueue.main.async {
                self.errorItem = AlertError(message: errorMsg, fullMessage: nil)
            }
            AppStorageContext.defaults.removeObject(forKey: "batchFileBookmark")
            appState.batchFileURL = nil
            DispatchQueue.main.async {
                appState.batchFilePath = ""
            }
        }
    }
    
    func resetAppState() {
        appState.prompt = ""
        appState.ui.imageSlots = []
        appState.ui.outputImages = []
        appState.ui.outputTexts = []
        appState.ui.outputPaths = []
        appState.ui.currentOutputIndex = 0
        isLoading = false
        progress = 0.0
        isCancelled = false
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        errorItem = nil
        appState.batchFilePath = ""
        // startPrompt = "1"  // Commented as in original; remove if unused
        // endPrompt = ""     // Commented as in original; remove if unused
    }}
