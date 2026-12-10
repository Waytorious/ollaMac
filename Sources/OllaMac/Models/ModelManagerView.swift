import AppKit
import OllamaKit
import SwiftUI

struct ModelManagerView: View {
    @ObservedObject var chatController: ChatController
    let onClose: () -> Void

    @State private var selectedTab: Int = 0
    @State private var searchQuery: String = ""
    @State private var searchResults: [LibraryModelResult] = []
    @State private var isSearching: Bool = false
    @State private var searchError: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var modelToDelete: OllamaModelInfo?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Models")
                    .font(.system(size: 16, weight: .bold))

                Spacer()

                Picker("", selection: $selectedTab) {
                    Text("Installed (\(chatController.models.count))").tag(0)
                    Text("Download").tag(1)
                }
                .pickerStyle(SegmentedPickerStyle())
                .frame(width: 240)

                Spacer()

                Button("Refresh") {
                    Task { @MainActor in
                        await chatController.refreshModels()
                    }
                }
                Button("Done", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)

            Divider()

            if let pull = chatController.pullState {
                pullBanner(pull)
                Divider()
            }

            if selectedTab == 0 {
                installedListView
            } else {
                downloadCatalogView
            }
        }
        .frame(width: 620, height: 500)
        .onDisappear {
            searchTask?.cancel()
        }
        .alert(item: $modelToDelete) { model in
            Alert(
                title: Text("Delete \(model.name)?"),
                message: Text("This removes the model weights from disk. You can re-download it later."),
                primaryButton: .destructive(Text("Delete")) {
                    Task { @MainActor in
                        await chatController.deleteModel(name: model.name)
                    }
                },
                secondaryButton: .cancel()
            )
        }
    }

    private func pullBanner(_ pull: ModelPullState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Downloading \(pull.modelName)")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                if pull.totalBytes > 0 {
                    let done = ByteCountFormatter.string(fromByteCount: pull.completedBytes, countStyle: .file)
                    let total = ByteCountFormatter.string(fromByteCount: pull.totalBytes, countStyle: .file)
                    if let speed = pull.formattedSpeedAndETA {
                        Text("\(done) / \(total) · \(speed)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    } else {
                        Text("\(done) / \(total)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                }
                Button("Cancel") {
                    chatController.cancelPull()
                }
                .font(.system(size: 11.5))
            }

            ProgressView(value: pull.totalBytes > 0 ? pull.fractionCompleted : nil)

            Text(pull.status)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(NSColor.controlBackgroundColor))
    }

    @ViewBuilder
    private var installedListView: some View {
        if chatController.models.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "tray")
                    .font(.system(size: 32))
                    .foregroundColor(.secondary)
                Text("No Installed Models")
                    .font(.system(size: 15, weight: .semibold))
                Text("Switch to the Download tab to search and download a model.")
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                Button("Browse Downloads") {
                    selectedTab = 1
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(chatController.models) { model in
                        installedModelRow(model)
                    }
                }
                .padding(16)
            }
        }
    }

    private func installedModelRow(_ model: OllamaModelInfo) -> some View {
        let runningInfo = chatController.runningModels.first(where: { $0.name == model.name })
        let isActive = chatController.selectedModelName == model.name

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(model.name)
                        .font(.system(size: 13.5, weight: .semibold))
                    if isActive {
                        ModelBadgeView(text: "Active", color: Color.accentColor)
                    }
                    if runningInfo != nil {
                        ModelBadgeView(text: "Loaded", color: Color(NSColor.systemGreen))
                    }
                }

                HStack(spacing: 8) {
                    Text(model.formattedSize)
                    if !model.parameterSize.isEmpty {
                        Text("· \(model.parameterSize)")
                    }
                    if !model.quantizationLevel.isEmpty {
                        Text("· \(model.quantizationLevel)")
                    }
                    if model.capabilities.contextLength > 0 {
                        Text("· \(model.capabilities.contextLength / 1024)K ctx")
                    }
                }
                .font(.system(size: 11))
                .foregroundColor(.secondary)

                HStack(spacing: 6) {
                    if model.supportsImages {
                        ModelBadgeView(text: "Vision", color: Color(NSColor.systemBlue))
                    }
                    if model.capabilities.supportsThinking {
                        ModelBadgeView(text: "Thinking", color: Color(NSColor.systemPurple))
                    }
                    if model.capabilities.supportsTools {
                        ModelBadgeView(text: "Tools", color: Color(NSColor.systemTeal))
                    }
                    if model.capabilities.isEmbeddingOnly {
                        ModelBadgeView(text: "Embedding", color: Color(NSColor.systemGray))
                    }
                }
            }

            Spacer()

            HStack(spacing: 8) {
                if runningInfo != nil {
                    Button("Unload") {
                        Task { @MainActor in
                            await chatController.unloadModel(name: model.name)
                        }
                    }
                    .help("Unload from memory")
                }

                if model.isChatCapable && !isActive {
                    Button("Use") {
                        chatController.selectModel(model.name)
                        onClose()
                    }
                }

                Button(action: {
                    modelToDelete = model
                }) {
                    Image(systemName: "trash")
                        .foregroundColor(Color(NSColor.systemRed))
                }
                .buttonStyle(PlainButtonStyle())
                .help("Delete \(model.name)")
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(NSColor.controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isActive ? Color.accentColor.opacity(0.6) : AppTheme.hairline.opacity(0.4), lineWidth: 0.75)
        )
    }

    private var downloadCatalogView: some View {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                    TextField(
                        "Search Ollama library or enter tag (e.g. gemma4, qwen3, llama3.2:3b)…",
                        text: $searchQuery,
                        onCommit: { triggerSearch(immediate: true) }
                    )
                    .textFieldStyle(PlainTextFieldStyle())

                    if !searchQuery.isEmpty {
                        Button(action: {
                            searchQuery = ""
                            searchResults = []
                            searchError = nil
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(PlainButtonStyle())
                        .help("Clear Search")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(NSColor.textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(AppTheme.hairline.opacity(0.6), lineWidth: 0.75)
                )

                Button("Download Tag") {
                    startPull(tag: trimmedQuery)
                }
                .disabled(trimmedQuery.isEmpty || chatController.pullState != nil)
                .help("Download exact tag directly")
            }
            .padding(16)
            .onChange(of: searchQuery) { _ in
                triggerSearch(immediate: false)
            }

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if trimmedQuery.isEmpty {
                        Text("Recommended Models")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.secondary)

                        ForEach(OllamaModelCatalog.recommended) { option in
                            recommendedRow(option)
                        }
                    } else {
                        if isSearching {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .scaleEffect(0.65)
                                    .frame(width: 16, height: 16)
                                Text("Searching Ollama library for \"\(trimmedQuery)\"…")
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 6)
                        }

                        if !searchResults.isEmpty {
                            Text("Search Results (\(searchResults.count))")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.secondary)

                            ForEach(searchResults) { result in
                                LibraryModelRow(
                                    result: result,
                                    installedModels: chatController.models,
                                    isPullActive: chatController.pullState != nil,
                                    onDownload: { tag in
                                        startPull(tag: tag)
                                    }
                                )
                            }
                        } else if !isSearching {
                            let localMatches = matchingRecommended(for: trimmedQuery)
                            if let searchError {
                                Text("Live search unavailable: \(searchError)")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                            } else {
                                Text("No library models matched \"\(trimmedQuery)\".")
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                            }

                            if !localMatches.isEmpty {
                                Text("Matching Recommended Models")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.secondary)
                                    .padding(.top, 4)

                                ForEach(localMatches) { option in
                                    recommendedRow(option)
                                }
                            }

                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Pull \"\(trimmedQuery)\" directly")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text("Downloads any valid Ollama registry tag directly.")
                                        .font(.system(size: 11.5))
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Button("Download") {
                                    startPull(tag: trimmedQuery)
                                }
                                .disabled(chatController.pullState != nil)
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color(NSColor.controlBackgroundColor))
                            )
                        }
                    }
                }
                .padding(16)
            }
        }
    }

    private func recommendedRow(_ option: CuratedModelOption) -> some View {
        let alreadyInstalled = chatController.models.contains(where: { $0.name == option.tag })
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(option.title)
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(option.tag)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                    ModelBadgeView(text: option.category.rawValue, color: Color.accentColor)
                    if option.supportsVision {
                        ModelBadgeView(text: "Vision", color: Color(NSColor.systemBlue))
                    }
                    if option.supportsThinking {
                        ModelBadgeView(text: "Thinking", color: Color(NSColor.systemPurple))
                    }
                }
                Text(option.summary)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }

            Spacer()

            Text(option.approximateSize)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.secondary)

            if alreadyInstalled {
                Text("Installed")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(Color(NSColor.systemGreen))
            } else {
                Button("Download") {
                    startPull(tag: option.tag)
                }
                .disabled(chatController.pullState != nil)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(NSColor.controlBackgroundColor))
        )
    }

    private func matchingRecommended(for query: String) -> [CuratedModelOption] {
        let lower = query.lowercased()
        return OllamaModelCatalog.recommended.filter { option in
            option.title.lowercased().contains(lower)
                || option.tag.lowercased().contains(lower)
                || option.summary.lowercased().contains(lower)
        }
    }

    private func triggerSearch(immediate: Bool) {
        searchTask?.cancel()
        let raw = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            isSearching = false
            searchResults = []
            searchError = nil
            return
        }

        let effectiveQuery = raw.split(separator: ":", maxSplits: 1).first.map(String.init) ?? raw
        isSearching = true
        searchError = nil

        searchTask = Task { @MainActor in
            if !immediate {
                try? await Task.sleep(nanoseconds: 280_000_000)
                if Task.isCancelled { return }
            }
            do {
                let results = try await OllamaLibrarySearch.search(query: effectiveQuery)
                if Task.isCancelled { return }
                self.searchResults = results
                self.searchError = nil
            } catch {
                if Task.isCancelled { return }
                self.searchResults = []
                self.searchError = error.localizedDescription
            }
            self.isSearching = false
        }
    }

    private func startPull(tag: String) {
        let cleaned = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, chatController.pullState == nil else { return }
        Task { @MainActor in
            await chatController.pullModel(tag: cleaned)
        }
    }
}

private struct LibraryModelRow: View {
    let result: LibraryModelResult
    let installedModels: [OllamaModelInfo]
    let isPullActive: Bool
    let onDownload: (String) -> Void

    @State private var selectedSize: String = ""
    @State private var detailedTags: [LibraryModelTag] = []
    @State private var isLoadingTags = false
    @State private var showTagSizes = false

    private var sizeChoices: [String] {
        if result.sizes.isEmpty {
            return ["latest"]
        }
        return result.sizes
    }

    private var activeVariant: String {
        if !selectedSize.isEmpty {
            return selectedSize
        }
        return sizeChoices.first ?? "latest"
    }

    private var targetPullTag: String {
        activeVariant == "latest" ? "\(result.name):latest" : "\(result.name):\(activeVariant)"
    }

    private var isAlreadyInstalled: Bool {
        installedModels.contains { model in
            model.name == targetPullTag || (activeVariant == "latest" && model.displayName == result.name)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(result.name)
                            .font(.system(size: 13.5, weight: .semibold))

                        ForEach(result.capabilities, id: \.self) { cap in
                            ModelBadgeView(text: cap.capitalized, color: badgeColor(for: cap))
                        }

                        if !result.pulls.isEmpty {
                            Text("· \(result.pulls) pulls")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        if !result.contextWindow.isEmpty {
                            Text("· \(result.contextWindow) ctx")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }

                    if !result.description.isEmpty {
                        Text(result.description)
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                    }
                }

                Spacer()

                if isAlreadyInstalled {
                    Text("Installed")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(Color(NSColor.systemGreen))
                } else {
                    Button("Download \(activeVariant == "latest" ? "" : ":\(activeVariant)")") {
                        onDownload(targetPullTag)
                    }
                    .disabled(isPullActive)
                }
            }

            HStack(spacing: 6) {
                ForEach(sizeChoices, id: \.self) { size in
                    let isSelected = (size == activeVariant)
                    Button(action: {
                        selectedSize = size
                    }) {
                        Text(size)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium, design: .monospaced))
                            .foregroundColor(isSelected ? .white : Color(NSColor.labelColor))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(isSelected ? Color.accentColor : Color(NSColor.textBackgroundColor).opacity(0.7))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .stroke(isSelected ? Color.accentColor : AppTheme.hairline.opacity(0.45), lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(PlainButtonStyle())
                }

                Spacer()

                Button(showTagSizes ? "Hide Sizes" : "Exact Sizes…") {
                    toggleSizes()
                }
                .font(.system(size: 11))
                .buttonStyle(LinkButtonStyle())
            }

            if showTagSizes {
                if isLoadingTags {
                    HStack(spacing: 6) {
                        ProgressView()
                            .scaleEffect(0.55)
                            .frame(width: 14, height: 14)
                        Text("Loading tag sizes…")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                } else if !detailedTags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(detailedTags.prefix(12)) { tag in
                                Button(action: {
                                    selectedSize = tag.tagName
                                }) {
                                    HStack(spacing: 4) {
                                        Text(tag.tagName)
                                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        if !tag.sizeDescription.isEmpty {
                                            Text("(\(tag.sizeDescription))")
                                                .font(.system(size: 10.5))
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(Color(NSColor.textBackgroundColor).opacity(0.8))
                                    )
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(NSColor.controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(AppTheme.hairline.opacity(0.35), lineWidth: 0.5)
        )
    }

    private func toggleSizes() {
        showTagSizes.toggle()
        if showTagSizes && detailedTags.isEmpty && !isLoadingTags {
            isLoadingTags = true
            Task { @MainActor in
                let tags = (try? await OllamaLibrarySearch.fetchTags(forModel: result.name)) ?? []
                self.detailedTags = tags
                self.isLoadingTags = false
            }
        }
    }

    private func badgeColor(for cap: String) -> Color {
        switch cap.lowercased() {
        case "vision":
            return Color(NSColor.systemBlue)
        case "thinking":
            return Color(NSColor.systemPurple)
        case "tools":
            return Color(NSColor.systemTeal)
        case "audio":
            return Color(NSColor.systemOrange)
        case "embedding":
            return Color(NSColor.systemGray)
        default:
            return Color.accentColor
        }
    }
}

private struct ModelBadgeView: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(color.opacity(0.14))
            )
    }
}
