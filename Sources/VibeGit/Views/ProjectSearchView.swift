import SwiftUI
import Observation

// MARK: - Persistent Sidebar Search State

@MainActor
@Observable
final class WorkspaceSearchState {
    var options = WorkspaceSearchOptions()
    var replaceText: String = ""
    var showReplace: Bool = false
    var preserveCase: Bool = false
    var showDetails: Bool = false

    var result: WorkspaceSearchResult = .empty
    var isSearching: Bool = false
    var collapsedFiles: Set<String> = []
    var selectedMatchID: String? = nil
    var lastSearchedRepoPath: String? = nil

    private let service = WorkspaceSearchService()
    private var searchTask: Task<Void, Never>?

    var allFilesCollapsed: Bool {
        !result.files.isEmpty && result.files.allSatisfy { collapsedFiles.contains($0.relativePath) }
    }

    var canClear: Bool {
        !options.query.isEmpty || !replaceText.isEmpty || !result.files.isEmpty || result.errorMessage != nil
    }

    func scheduleSearch(in repoPath: String?, immediate: Bool = false) {
        searchTask?.cancel()
        lastSearchedRepoPath = repoPath

        guard let repoPath, !repoPath.isEmpty else {
            isSearching = false
            result = .empty
            return
        }

        let currentOptions = options
        guard !currentOptions.query.isEmpty else {
            isSearching = false
            result = .empty
            selectedMatchID = nil
            return
        }

        isSearching = true
        let svc = service

        searchTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(nanoseconds: 220_000_000)
            }
            guard !Task.isCancelled else { return }

            let searchResult = await Task.detached(priority: .userInitiated) {
                svc.search(in: repoPath, options: currentOptions)
            }.value

            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.result = searchResult
            self.isSearching = false
            // Prune collapsed entries that are no longer in results
            let validPaths = Set(searchResult.files.map(\.relativePath))
            self.collapsedFiles = self.collapsedFiles.intersection(validPaths)
        }
    }

    func clearSearch() {
        searchTask?.cancel()
        options.query = ""
        replaceText = ""
        result = .empty
        isSearching = false
        collapsedFiles.removeAll()
        selectedMatchID = nil
    }

    func toggleCollapseAll() {
        if allFilesCollapsed {
            collapsedFiles.removeAll()
        } else {
            collapsedFiles = Set(result.files.map(\.relativePath))
        }
    }

    func toggleFileCollapsed(_ relativePath: String) {
        if collapsedFiles.contains(relativePath) {
            collapsedFiles.remove(relativePath)
        } else {
            collapsedFiles.insert(relativePath)
        }
    }

    func dismissFile(_ relativePath: String) {
        guard let idx = result.files.firstIndex(where: { $0.relativePath == relativePath }) else { return }
        let removedCount = result.files[idx].matches.count
        result.files.remove(at: idx)
        result.totalMatchCount = max(0, result.totalMatchCount - removedCount)
        collapsedFiles.remove(relativePath)
    }

    func dismissMatch(_ match: SearchLineMatch) {
        guard let fileIdx = result.files.firstIndex(where: { $0.relativePath == match.relativePath }) else { return }
        let before = result.files[fileIdx].matches.count
        result.files[fileIdx].matches.removeAll { $0.id == match.id }
        let after = result.files[fileIdx].matches.count
        result.totalMatchCount = max(0, result.totalMatchCount - (before - after))
        if result.files[fileIdx].matches.isEmpty {
            result.files.remove(at: fileIdx)
            collapsedFiles.remove(match.relativePath)
        }
    }

    func replaceSingleMatch(
        _ match: SearchLineMatch,
        in repoPath: String
    ) throws -> Bool {
        let replaced = try service.replaceSingleMatch(
            in: repoPath,
            match: match,
            replacementTemplate: replaceText,
            options: options,
            preserveCase: preserveCase
        )
        if replaced {
            scheduleSearch(in: repoPath, immediate: true)
        }
        return replaced
    }

    func replaceInFile(
        _ file: SearchFileResult,
        in repoPath: String
    ) throws -> Int {
        let count = try service.replaceMatchesInFile(
            in: repoPath,
            fileResult: file,
            replacementTemplate: replaceText,
            options: options,
            preserveCase: preserveCase
        )
        if count > 0 {
            scheduleSearch(in: repoPath, immediate: true)
        }
        return count
    }

    func replaceAll(in repoPath: String) throws -> (filesModified: Int, replacementsMade: Int) {
        let outcome = try service.replaceAll(
            in: repoPath,
            files: result.files,
            replacementTemplate: replaceText,
            options: options,
            preserveCase: preserveCase
        )
        if outcome.replacementsMade > 0 {
            scheduleSearch(in: repoPath, immediate: true)
        }
        return outcome
    }
}

// MARK: - VS Code-Style Project Search View

struct ProjectSearchView: View {
    @Environment(AppState.self) private var appState
    @FocusState private var isSearchFieldFocused: Bool
    @State private var showReplaceAllAlert: Bool = false
    @State private var replaceErrorMessage: String? = nil

    private var searchState: WorkspaceSearchState {
        appState.searchState
    }

    var body: some View {
        @Bindable var state = searchState

        VStack(spacing: 0) {
            headerBar
            Divider()
            searchControls(state: $state)
            Divider()
            resultsArea
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear {
            if searchState.lastSearchedRepoPath != appState.activeRepo?.path {
                searchState.scheduleSearch(in: appState.activeRepo?.path, immediate: true)
            }
            DispatchQueue.main.async {
                isSearchFieldFocused = true
            }
        }
        .onChange(of: appState.searchFocusToken) { _, _ in
            DispatchQueue.main.async {
                isSearchFieldFocused = true
            }
        }
        .onChange(of: appState.activeRepoID) { _, _ in
            searchState.scheduleSearch(in: appState.activeRepo?.path, immediate: true)
        }
        .onChange(of: searchState.options.query) { _, _ in
            searchState.scheduleSearch(in: appState.activeRepo?.path, immediate: false)
        }
        .onChange(of: searchState.options.isCaseSensitive) { _, _ in
            searchState.scheduleSearch(in: appState.activeRepo?.path, immediate: true)
        }
        .onChange(of: searchState.options.isWholeWord) { _, _ in
            searchState.scheduleSearch(in: appState.activeRepo?.path, immediate: true)
        }
        .onChange(of: searchState.options.isRegex) { _, _ in
            searchState.scheduleSearch(in: appState.activeRepo?.path, immediate: true)
        }
        .onChange(of: searchState.options.includePattern) { _, _ in
            searchState.scheduleSearch(in: appState.activeRepo?.path, immediate: false)
        }
        .onChange(of: searchState.options.excludePattern) { _, _ in
            searchState.scheduleSearch(in: appState.activeRepo?.path, immediate: false)
        }
        .onChange(of: searchState.options.useIgnoreFiles) { _, _ in
            searchState.scheduleSearch(in: appState.activeRepo?.path, immediate: true)
        }
        .alert("确认全部替换？", isPresented: $showReplaceAllAlert) {
            Button("替换", role: .destructive) {
                performReplaceAll()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将 \(searchState.result.files.count) 个文件中的 \(searchState.result.totalMatchCount) 个匹配项替换为「\(searchState.replaceText)」？")
        }
        .alert(
            "替换失败",
            isPresented: Binding(
                get: { replaceErrorMessage != nil },
                set: { if !$0 { replaceErrorMessage = nil } }
            )
        ) {
            Button("知道了", role: .cancel) {
                replaceErrorMessage = nil
            }
        } message: {
            Text(replaceErrorMessage ?? "")
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 6) {
            Text("搜索")
                .font(XcodeTheme.panelHeader)
                .lineLimit(1)

            Spacer()

            Button {
                searchState.scheduleSearch(in: appState.activeRepo?.path, immediate: true)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .disabled(searchState.options.query.isEmpty || appState.activeRepo == nil)
            .help("刷新搜索")

            Button {
                searchState.clearSearch()
            } label: {
                Image(systemName: "xmark.circle")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .disabled(!searchState.canClear)
            .help("清除搜索结果")

            Button {
                searchState.toggleCollapseAll()
            } label: {
                Image(systemName: searchState.allFilesCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .disabled(searchState.result.files.isEmpty)
            .help(searchState.allFilesCollapsed ? "全部展开" : "全部折叠")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - Search & Replace Controls

    private func searchControls(state: Bindable<WorkspaceSearchState>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 4) {
                // VS Code-style chevron to toggle Replace row
                Button {
                    withAnimation(.easeInOut(duration: 0.12)) {
                        searchState.showReplace.toggle()
                    }
                } label: {
                    Image(systemName: searchState.showReplace ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: searchState.showReplace ? 52 : 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(searchState.showReplace ? "隐藏替换" : "切换替换")

                VStack(spacing: 5) {
                    // Search Input Box
                    HStack(spacing: 3) {
                        TextField("搜索", text: state.options.query)
                            .textFieldStyle(.plain)
                            .font(XcodeTheme.toolbarControl)
                            .focused($isSearchFieldFocused)
                            .onSubmit {
                                searchState.scheduleSearch(in: appState.activeRepo?.path, immediate: true)
                            }

                        SearchOptionToggleButton(
                            label: "Aa",
                            isSelected: searchState.options.isCaseSensitive,
                            tooltip: "区分大小写"
                        ) {
                            searchState.options.isCaseSensitive.toggle()
                        }

                        SearchOptionToggleButton(
                            label: "ab",
                            underline: true,
                            isSelected: searchState.options.isWholeWord,
                            tooltip: "全字匹配"
                        ) {
                            searchState.options.isWholeWord.toggle()
                        }

                        SearchOptionToggleButton(
                            label: ".*",
                            isSelected: searchState.options.isRegex,
                            tooltip: "使用正则表达式"
                        ) {
                            searchState.options.isRegex.toggle()
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(
                                searchState.result.errorMessage != nil
                                    ? Color.red.opacity(0.75)
                                    : (isSearchFieldFocused ? Color.accentColor.opacity(0.75) : Color(nsColor: .separatorColor)),
                                lineWidth: 1
                            )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 4))

                    // Replace Input Box
                    if searchState.showReplace {
                        HStack(spacing: 4) {
                            HStack(spacing: 3) {
                                TextField("替换", text: state.replaceText)
                                    .textFieldStyle(.plain)
                                    .font(XcodeTheme.toolbarControl)
                                    .onSubmit {
                                        if !searchState.result.files.isEmpty {
                                            showReplaceAllAlert = true
                                        }
                                    }

                                SearchOptionToggleButton(
                                    label: "AB",
                                    isSelected: searchState.preserveCase,
                                    tooltip: "保留大小写"
                                ) {
                                    searchState.preserveCase.toggle()
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(Color(nsColor: .controlBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 4))

                            Button {
                                showReplaceAllAlert = true
                            } label: {
                                Image(systemName: "arrow.2.squarepath")
                                    .font(.system(size: 11))
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .disabled(searchState.result.files.isEmpty || appState.activeRepo == nil)
                            .help("全部替换")
                        }
                    }
                }
            }

            // Details toggle ("..." button, matching VS Code)
            HStack {
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.12)) {
                        searchState.showDetails.toggle()
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(hasActiveDetailFilters ? Color.accentColor : Color.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(searchState.showDetails ? Color.accentColor.opacity(0.14) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                .buttonStyle(.plain)
                .help("切换搜索详细信息（包含/排除的文件）")
            }

            if searchState.showDetails {
                VStack(alignment: .leading, spacing: 5) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("包含的文件")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        TextField("例如 *.swift, Sources/**", text: state.options.includePattern)
                            .textFieldStyle(.plain)
                            .font(XcodeTheme.toolbarControl)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3.5)
                            .background(Color(nsColor: .controlBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .onSubmit {
                                searchState.scheduleSearch(in: appState.activeRepo?.path, immediate: true)
                            }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("排除的文件")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 3) {
                            TextField("例如 *.md, Tests/**", text: state.options.excludePattern)
                                .textFieldStyle(.plain)
                                .font(XcodeTheme.toolbarControl)
                                .onSubmit {
                                    searchState.scheduleSearch(in: appState.activeRepo?.path, immediate: true)
                                }

                            Button {
                                searchState.options.useIgnoreFiles.toggle()
                            } label: {
                                Image(systemName: "doc.badge.gearshape")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(searchState.options.useIgnoreFiles ? Color.accentColor : Color.secondary)
                                    .frame(width: 20, height: 18)
                                    .background(searchState.options.useIgnoreFiles ? Color.accentColor.opacity(0.18) : Color.clear)
                                    .clipShape(RoundedRectangle(cornerRadius: 3))
                            }
                            .buttonStyle(.plain)
                            .help(searchState.options.useIgnoreFiles ? "已启用：使用排除设置和 .gitignore 忽略文件" : "已禁用：包含被 .gitignore 忽略的文件")
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3.5)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                }
                .padding(.leading, 18)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.45))
    }

    private var hasActiveDetailFilters: Bool {
        !searchState.options.includePattern.trimmingCharacters(in: .whitespaces).isEmpty ||
        !searchState.options.excludePattern.trimmingCharacters(in: .whitespaces).isEmpty ||
        !searchState.options.useIgnoreFiles
    }

    // MARK: - Results Area

    @ViewBuilder
    private var resultsArea: some View {
        if appState.activeRepo == nil {
            VStack(spacing: 6) {
                Spacer()
                Text("请先选择或添加仓库")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                // Summary / Error bar
                if let error = searchState.result.errorMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                        Text(error)
                            .font(XcodeTheme.sidebarSecondary)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.10))
                    Divider()
                } else if searchState.isSearching {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("正在搜索...")
                            .font(XcodeTheme.sidebarSecondary)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                } else if !searchState.options.query.isEmpty {
                    HStack(spacing: 4) {
                        if searchState.result.files.isEmpty {
                            Text("未找到结果")
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("\(searchState.result.totalMatchCount) 个结果，位于 \(searchState.result.files.count) 个文件中")
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.secondary)
                            if searchState.result.isTruncated {
                                Text("(已截断)")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                }

                // Result tree
                if searchState.options.query.isEmpty {
                    VStack(spacing: 6) {
                        Spacer()
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 24))
                            .foregroundStyle(.tertiary)
                        Text("输入关键词在工作区文件中搜索")
                            .font(XcodeTheme.sidebarSecondary)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !searchState.result.files.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(searchState.result.files) { file in
                                fileResultSection(file)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                } else {
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func fileResultSection(_ file: SearchFileResult) -> some View {
        let isCollapsed = searchState.collapsedFiles.contains(file.relativePath)

        SearchFileHeaderRow(
            file: file,
            isCollapsed: isCollapsed,
            showReplace: searchState.showReplace,
            onToggle: {
                searchState.toggleFileCollapsed(file.relativePath)
            },
            onReplaceFile: {
                performReplaceInFile(file)
            },
            onDismissFile: {
                searchState.dismissFile(file.relativePath)
            },
            onOpenFile: {
                appState.openProjectFile(relativePath: file.relativePath)
            },
            onOpenExternal: {
                appState.openInExternalEditor(relativePath: file.relativePath)
            },
            onRevealInFinder: {
                appState.revealInFinder(relativePath: file.relativePath)
            }
        )

        if !isCollapsed {
            ForEach(file.matches) { match in
                SearchMatchRow(
                    match: match,
                    isSelected: searchState.selectedMatchID == match.id,
                    showReplace: searchState.showReplace,
                    replacementText: searchState.showReplace
                        ? WorkspaceSearchService.replacementPreview(
                            for: match.matchedText,
                            replacementTemplate: searchState.replaceText,
                            options: searchState.options,
                            preserveCase: searchState.preserveCase
                        )
                        : nil,
                    onSelect: {
                        searchState.selectedMatchID = match.id
                        appState.openProjectFile(
                            relativePath: match.relativePath,
                            line: match.lineNumber,
                            column: match.column,
                            matchLength: match.matchLength
                        )
                    },
                    onReplaceSingle: {
                        performReplaceSingle(match)
                    },
                    onDismissMatch: {
                        searchState.dismissMatch(match)
                    }
                )
            }
        }
    }

    // MARK: - Replace Actions

    private func performReplaceSingle(_ match: SearchLineMatch) {
        guard let repoPath = appState.activeRepo?.path else { return }
        do {
            if try searchState.replaceSingleMatch(match, in: repoPath) {
                refreshAfterReplace(affectedPaths: [match.relativePath])
            }
        } catch {
            replaceErrorMessage = error.localizedDescription
        }
    }

    private func performReplaceInFile(_ file: SearchFileResult) {
        guard let repoPath = appState.activeRepo?.path else { return }
        do {
            let count = try searchState.replaceInFile(file, in: repoPath)
            if count > 0 {
                refreshAfterReplace(affectedPaths: [file.relativePath])
            }
        } catch {
            replaceErrorMessage = error.localizedDescription
        }
    }

    private func performReplaceAll() {
        guard let repoPath = appState.activeRepo?.path else { return }
        let affected = Set(searchState.result.files.map(\.relativePath))
        do {
            let outcome = try searchState.replaceAll(in: repoPath)
            if outcome.replacementsMade > 0 {
                refreshAfterReplace(affectedPaths: affected)
            }
        } catch {
            replaceErrorMessage = error.localizedDescription
        }
    }

    private func refreshAfterReplace(affectedPaths: Set<String>) {
        Task {
            await appState.refreshActiveRepo()
            if let openPath = appState.diffTarget?.filePath, affectedPaths.contains(openPath) {
                appState.openProjectFile(relativePath: openPath)
            }
        }
    }
}

// MARK: - Inline Option Toggle Button (Aa / ab / .* / AB)

private struct SearchOptionToggleButton: View {
    let label: String
    var underline: Bool = false
    let isSelected: Bool
    let tooltip: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular, design: .monospaced))
                .underline(underline)
                .foregroundStyle(isSelected ? Color.accentColor : (isHovering ? Color.primary : Color.secondary))
                .frame(minWidth: 20, minHeight: 18)
                .padding(.horizontal, 2)
                .background(
                    isSelected
                        ? Color.accentColor.opacity(0.18)
                        : (isHovering ? Color.secondary.opacity(0.12) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(isSelected ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(tooltip)
    }
}

// MARK: - File Result Header Row

private struct SearchFileHeaderRow: View {
    let file: SearchFileResult
    let isCollapsed: Bool
    let showReplace: Bool
    let onToggle: () -> Void
    let onReplaceFile: () -> Void
    let onDismissFile: () -> Void
    let onOpenFile: () -> Void
    let onOpenExternal: () -> Void
    let onRevealInFinder: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 5) {
            Button(action: onToggle) {
                HStack(spacing: 5) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)

                    FileIconView(path: file.relativePath)

                    Text(file.fileName)
                        .font(XcodeTheme.sidebarFolder)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if !file.directoryPath.isEmpty {
                        Text(file.directoryPath)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isHovering {
                if showReplace {
                    Button(action: onReplaceFile) {
                        Image(systemName: "arrow.2.squarepath")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("替换此文件中的全部匹配项")
                }

                Button(action: onDismissFile) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("从搜索结果中移除")
            }

            Text("\(file.matches.count)")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color.secondary.opacity(0.14))
                .clipShape(Capsule())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(isHovering ? Color.secondary.opacity(0.08) : Color.clear)
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("在内置编辑器打开", action: onOpenFile)
            Button("在外部编辑器打开", action: onOpenExternal)
            Button("在 Finder 中显示", action: onRevealInFinder)
            Divider()
            Button("从搜索结果中移除", action: onDismissFile)
        }
    }
}

// MARK: - Single Match Line Row

private struct SearchMatchRow: View {
    let match: SearchLineMatch
    let isSelected: Bool
    let showReplace: Bool
    let replacementText: String?
    let onSelect: () -> Void
    let onReplaceSingle: () -> Void
    let onDismissMatch: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onSelect) {
                HStack(spacing: 6) {
                    Text("\(match.lineNumber)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .frame(minWidth: 24, alignment: .trailing)

                    Text(highlightedPreview)
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isHovering {
                if showReplace {
                    Button(action: onReplaceSingle) {
                        Image(systemName: "arrow.2.squarepath")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("替换此匹配项")
                }

                Button(action: onDismissMatch) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("移除此结果")
            }
        }
        .padding(.leading, 22)
        .padding(.trailing, 8)
        .padding(.vertical, 2.5)
        .background(
            isSelected
                ? Color.accentColor.opacity(0.18)
                : (isHovering ? Color.secondary.opacity(0.07) : Color.clear)
        )
        .onHover { isHovering = $0 }
    }

    private var highlightedPreview: AttributedString {
        let nsPreview = match.previewText as NSString
        let loc = max(0, min(match.previewMatchLocation, nsPreview.length))
        let len = max(0, min(match.previewMatchLength, nsPreview.length - loc))

        let prefix = nsPreview.substring(to: loc)
        let matched = nsPreview.substring(with: NSRange(location: loc, length: len))
        let suffix = nsPreview.substring(from: loc + len)

        var result = AttributedString(prefix)
        result.foregroundColor = .primary

        if showReplace, let replacementText {
            var oldAttr = AttributedString(matched)
            oldAttr.strikethroughStyle = .single
            oldAttr.backgroundColor = Color.red.opacity(0.22)
            oldAttr.foregroundColor = .primary
            result.append(oldAttr)

            if !replacementText.isEmpty {
                var newAttr = AttributedString(replacementText)
                newAttr.backgroundColor = Color.green.opacity(0.24)
                newAttr.foregroundColor = .primary
                result.append(newAttr)
            }
        } else {
            var matchAttr = AttributedString(matched)
            matchAttr.backgroundColor = Color.orange.opacity(0.32)
            matchAttr.foregroundColor = .primary
            result.append(matchAttr)
        }

        var suffixAttr = AttributedString(suffix)
        suffixAttr.foregroundColor = .primary
        result.append(suffixAttr)

        return result
    }
}
