import SwiftUI
import AppKit

struct SemanticModelSettingsView: View {
    @State private var selectedModelID = SettingsManager.shared.semanticSearchModelID
    @State private var searchModelID = SettingsManager.shared.semanticSearchModelID
    @State private var comparisonModelID = SettingsManager.shared.imageComparisonModelID
    @State private var source = SettingsManager.shared.semanticDownloadSource
    @State private var customURL = SettingsManager.shared.semanticCustomDownloadURL
    @State private var storagePath = SettingsManager.shared.semanticModelStoragePath
    @State private var manager = SemanticModelManager.shared
    @State private var semanticCacheBytes: Int64 = 0
    @State private var isClearingSemanticCache = false

    private var selectedModel: SemanticModelDescriptor {
        SemanticModelDescriptor.model(id: selectedModelID)
    }

    private var storageURL: URL {
        storagePath.isEmpty
            ? SemanticModelStorage.defaultRootDirectory
            : URL(fileURLWithPath: storagePath, isDirectory: true).standardizedFileURL
    }

    var body: some View {
        Form {
            Section(localized("Default Models")) {
                Picker(localized("Semantic Search"), selection: $searchModelID) {
                    ForEach(SemanticModelDescriptor.all) { model in
                        Text(model.displayName).tag(model.id)
                    }
                }
                .onChange(of: searchModelID) { _, value in
                    SettingsManager.shared.semanticSearchModelID = value
                }
                Picker(localized("Image Comparison"), selection: $comparisonModelID) {
                    ForEach(SemanticModelDescriptor.all) { model in
                        Text(model.displayName).tag(model.id)
                    }
                }
                .onChange(of: comparisonModelID) { _, value in
                    SettingsManager.shared.imageComparisonModelID = value
                }
                Text(localized("SigLIP 2 is the recommended default for both semantic search and optional image-comparison scoring. MobileCLIP remains available when speed or a smaller model is preferred."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(localized("Download Source")) {
                Picker(localized("Source"), selection: $source) {
                    ForEach(SemanticModelDownloadSource.allCases) { source in
                        Text(source.displayName).tag(source)
                    }
                }
                .onChange(of: source) { _, value in
                    SettingsManager.shared.semanticDownloadSource = value
                }

                if source == .custom {
                    TextField(localized("Mirror base URL"), text: $customURL)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: customURL) { _, value in
                            SettingsManager.shared.semanticCustomDownloadURL = value
                        }
                    Text(localized("The mirror must expose the same relative paths as apple/coreml-mobileclip and the CLIP tokenizer files."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if source == .modelScope {
                    Text(localized("MobileCLIP model files use ModelScope. Tokenizer files and SigLIP 2 fall back to Hugging Face when no matching ModelScope Core ML mirror exists."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section(localized("Model Storage")) {
                HStack(spacing: 8) {
                    Image(systemName: "externaldrive")
                        .foregroundStyle(.secondary)
                    Text(storageURL.path)
                        .font(.system(size: 10))
                        .lineLimit(1)
                        .truncationMode(.head)
                        .help(storageURL.path)
                    Spacer()
                    Button(localized("Choose Folder...")) { chooseStorageFolder() }
                }
                HStack {
                    Text(storagePath.isEmpty ? localized("Using the default Application Support location.") : localized("Using a custom model location."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        Task {
                            semanticCacheBytes = await SemanticSearchCache.shared.currentSizeBytes()
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help(localized("Refresh cache size"))
                    Button(localized("Reveal")) {
                        NSWorkspace.shared.open(storageURL)
                    }
                    .disabled(!FileManager.default.fileExists(atPath: storageURL.path))
                    Button(localized("Use Default")) { resetStorageFolder() }
                        .disabled(storagePath.isEmpty)
                }
                Text(localized("Changing this location does not move or delete models in the previous folder. Models already present in the selected folder are detected automatically."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(localized("Installed Model")) {
                Picker(localized("Manage"), selection: $selectedModelID) {
                    ForEach(SemanticModelDescriptor.all) { model in
                        Text(model.displayName).tag(model.id)
                    }
                }
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(selectedModel.displayName)
                        modelStateText
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    modelAction
                }

                if case .downloading(let progress, let file) = manager.state {
                    ProgressView(value: progress)
                    Text(localized("Downloading %@", file))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if case .compiling = manager.state {
                    ProgressView()
                    Text(localized("Compiling Core ML models"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if case .failed(let message) = manager.state {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section(localized("Search Cache")) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(localized("Image embeddings and recognized text"))
                        Text(ByteCountFormatter.string(fromByteCount: semanticCacheBytes, countStyle: .file))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(localized("Reveal")) {
                        NSWorkspace.shared.activateFileViewerSelecting([
                            SemanticSearchCache.shared.databaseURL
                        ])
                    }
                    .disabled(!FileManager.default.fileExists(atPath: SemanticSearchCache.shared.databaseURL.path))
                    Button(localized("Clear")) {
                        isClearingSemanticCache = true
                        Task {
                            await SemanticSearchCache.shared.removeAll()
                            semanticCacheBytes = await SemanticSearchCache.shared.currentSizeBytes()
                            isClearingSemanticCache = false
                        }
                    }
                    .disabled(isClearingSemanticCache || semanticCacheBytes == 0)
                }
                Text(localized("Cached entries are keyed by model, file size, and modification date. Changed files and model switches are reprocessed automatically."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Text(localized("Models run locally with Core ML and are not uploaded by Seeker."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .task {
            semanticCacheBytes = await SemanticSearchCache.shared.currentSizeBytes()
        }
    }

    @ViewBuilder
    private var modelStateText: some View {
        if selectedModel.availability == .planned {
            Text(localized("Not yet available"))
        } else if manager.isInstalled(selectedModel) {
            Text(localized("Installed"))
        } else if selectedModel.id == SemanticModelDescriptor.sigLIP2Base.id {
            Text(localized("About 356 MB"))
        } else {
            Text(localized("About 200 MB"))
        }
    }

    @ViewBuilder
    private var modelAction: some View {
        if selectedModel.availability == .planned {
            Button(localized("Unavailable")) {}
                .disabled(true)
        } else if manager.isInstalled(selectedModel) {
            Button(localized("Remove"), role: .destructive) {
                try? manager.remove(selectedModel)
            }
        } else if case .downloading = manager.state {
            Button(localized("Cancel")) { manager.cancelInstall() }
        } else if case .compiling = manager.state {
            Button(localized("Working...")) {}
                .disabled(true)
        } else {
            Button(localized("Download")) {
                manager.install(selectedModel, source: source, customURL: customURL)
            }
        }
    }

    private func chooseStorageFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = storageURL
        panel.prompt = localized("Choose")
        panel.message = localized("Choose where Seeker stores downloaded semantic models")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.standardizedFileURL.path
        guard path != storageURL.standardizedFileURL.path else { return }
        storagePath = path
        SettingsManager.shared.semanticModelStoragePath = path
        manager.storageLocationDidChange()
    }

    private func resetStorageFolder() {
        storagePath = ""
        SettingsManager.shared.semanticModelStoragePath = ""
        manager.storageLocationDidChange()
    }
}
