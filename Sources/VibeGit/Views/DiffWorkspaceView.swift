import SwiftUI

struct DiffWorkspaceView: View {
    @Environment(AppState.self) private var appState
    @State private var currentHunkIndex: Int = 0
    @State private var scrollToken: Int = 0
    @State private var scrollTarget: SideBySideDiffScrollTarget?

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            // Toolbar
            HStack(spacing: 8) {
                if let target = appState.diffTarget {
                    let descriptor = FileTypeIcon.descriptor(for: target.filePath)
                    FileIconView(path: target.filePath)

                    Text(target.filePath)
                        .font(XcodeTheme.monoBadgeBold)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .layoutPriority(0)
                        .help(target.filePath)

                    if appState.hasUnsavedDiffEdits {
                        HStack(spacing: 3) {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 6, height: 6)
                            Text("未保存")
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.red)
                        }
                        .fixedSize()
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.red.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    }

                    if descriptor.language != .plain {
                        Text(descriptor.language.displayName)
                            .font(XcodeTheme.sidebarSecondary)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.10))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }

                    if let encoding = appState.diffResult?.detectedEncodingName {
                        Text(encoding)
                            .font(XcodeTheme.sidebarSecondary)
                            .foregroundStyle(.orange)
                            .fixedSize()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }

                    if let result = appState.diffResult, result.guardReason == nil {
                        let stats = diffStats(for: result)
                        if stats.added > 0 || stats.deleted > 0 {
                            HStack(spacing: 4) {
                                if stats.added > 0 {
                                    Text("+\(stats.added)")
                                        .font(XcodeTheme.monoBadgeBold)
                                        .foregroundStyle(.green)
                                }
                                if stats.deleted > 0 {
                                    Text("-\(stats.deleted)")
                                        .font(XcodeTheme.monoBadgeBold)
                                        .foregroundStyle(.red)
                                }
                            }
                            .fixedSize()
                        }
                    }
                } else {
                    Text("Diff 与源码编辑视图")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if let target = appState.diffTarget {
                    // Display Mode Picker: Side-by-Side / Unified / Source
                    Picker("", selection: Binding(
                        get: { appState.diffDisplayMode },
                        set: { appState.setUserDiffDisplayMode($0) }
                    )) {
                        ForEach(DiffDisplayMode.allCases) { mode in
                            Label(mode.title, systemImage: mode.systemImage)
                                .tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 176)
                    .fixedSize()
                    .help(appState.shortcutManager.tooltip("切换 双排并排 / 单栏统一 / 仅源码编辑 模式", for: .cycleDiffMode))

                    // External Editor & Finder buttons
                    Button {
                        appState.openInExternalEditor(relativePath: target.filePath)
                    } label: {
                        Image(systemName: "arrow.up.forward.app")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .fixedSize()
                    .help(appState.shortcutManager.tooltip("在外部编辑器打开 (\(appState.defaultExternalEditor.name))", for: .openExternalEditor))

                    Button {
                        appState.revealInFinder(relativePath: target.filePath)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .fixedSize()
                    .help(appState.shortcutManager.tooltip("在 Finder 中显示", for: .revealInFinder))
                }

                if let result = appState.diffResult, result.guardReason == nil, !result.hunks.isEmpty {
                    HStack(spacing: 2) {
                        Button {
                            jumpToHunk(offset: -1, in: result.hunks)
                        } label: {
                            Image(systemName: "chevron.up")
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help(appState.shortcutManager.tooltip("上一个差异块", for: .prevHunk))

                        Text("\(min(currentHunkIndex + 1, result.hunks.count))/\(result.hunks.count)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 26)

                        Button {
                            jumpToHunk(offset: 1, in: result.hunks)
                        } label: {
                            Image(systemName: "chevron.down")
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help(appState.shortcutManager.tooltip("下一个差异块", for: .nextHunk))
                    }
                }

                if let result = appState.diffResult, result.guardReason == nil, !result.hunks.isEmpty,
                   case .workingFile = appState.diffTarget {
                    Menu("回滚块 (\(result.hunks.count))") {
                        ForEach(result.hunks) { hunk in
                            Button("回滚 \(hunk.summary)") {
                                Task { await appState.revertHunk(hunk) }
                            }
                        }
                    }
                    .controlSize(.small)
                }

                if appState.hasUnsavedDiffEdits {
                    Button("保存修改") {
                        Task { await appState.saveEditedRightContent() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .help(appState.shortcutManager.tooltip("保存右侧修改", for: .saveDiff))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            // Main Content
            if let repo = appState.activeRepo, !repo.isGitRepo {
                VStack(spacing: 14) {
                    Spacer()
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 40))
                        .foregroundStyle(.orange)
                    Text(repo.name)
                        .font(.title3.weight(.semibold))
                    Text(repo.path)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text("该文件夹尚未初始化为 Git 仓库")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await appState.initializeGitRepo(for: repo.id) }
                    } label: {
                        Label("git init 初始化仓库", systemImage: "terminal")
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let result = appState.diffResult, let target = appState.diffTarget {
                if let guardReason = result.guardReason {
                    guardCard(reason: guardReason, filePath: target.filePath, sizeBytes: result.fileSizeBytes)
                } else {
                    VStack(spacing: 0) {
                        if result.isTruncatedPreview {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text("当前为截断只读预览模式（仅加载前 200 KB），已禁用保存以保护原文件。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("在外部编辑器打开") {
                                    appState.openInExternalEditor(relativePath: target.filePath)
                                }
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.orange.opacity(0.12))
                            Divider()
                        } else if let encoding = result.detectedEncodingName, target.isEditable {
                            HStack(spacing: 8) {
                                Image(systemName: "info.circle.fill")
                                    .foregroundStyle(.orange)
                                Text("非 UTF-8 文件（\(encoding)）已设为只读以防编码损坏，请使用外部编辑器编辑。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("在外部编辑器打开") {
                                    appState.openInExternalEditor(relativePath: target.filePath)
                                }
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.orange.opacity(0.12))
                            Divider()
                        }

                        SideBySideDiffView(
                            diffResult: result,
                            filePath: target.filePath,
                            isEditable: target.isEditable,
                            displayMode: appState.diffDisplayMode,
                            fontSize: appState.editorFontSize,
                            clearToken: appState.diffClearToken,
                            scrollTarget: scrollTarget,
                            onRevertHunk: target.isEditable ? { hunk in
                                Task { await appState.revertHunk(hunk) }
                            } : nil
                        ) { updatedText in
                            appState.updateEditedRightContent(updatedText)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onChange(of: appState.diffTarget) { _, _ in
                        currentHunkIndex = 0
                        scrollTarget = nil
                    }
                    .onChange(of: appState.hunkJumpToken) { _, _ in
                        if let hunks = appState.diffResult?.hunks, !hunks.isEmpty {
                            jumpToHunk(offset: appState.hunkJumpOffset, in: hunks)
                        }
                    }
                    .onChange(of: appState.lineJumpToken) { _, _ in
                        scrollToken += 1
                        scrollTarget = SideBySideDiffScrollTarget(
                            line: appState.lineJumpLine,
                            column: appState.lineJumpColumn,
                            matchLength: appState.lineJumpLength,
                            token: scrollToken
                        )
                    }
                }
            } else {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.largeTitle)
                        .foregroundStyle(.tertiary)
                    Text("点击左侧变更文件或底部提交文件查看并排 Diff")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("双击工作区文件可快速进入源码编辑模式或使用外部编辑器打开")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func guardCard(reason: DiffGuardReason, filePath: String, sizeBytes: Int) -> some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: reason == .binary ? "doc.zipper" : "exclamationmark.shield.fill")
                .font(.system(size: 38))
                .foregroundStyle(.orange)

            Text(reason.title)
                .font(.headline)

            Text(filePath)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            Text(reason.detailDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            if sizeBytes > 0 {
                Text("文件大小：\(ByteCountFormatter.string(fromByteCount: Int64(sizeBytes), countStyle: .file))")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 10) {
                Button {
                    appState.openInExternalEditor(relativePath: filePath)
                } label: {
                    Label("用 \(appState.defaultExternalEditor.name) 打开", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    appState.revealInFinder(relativePath: filePath)
                } label: {
                    Label("在 Finder 中显示", systemImage: "folder")
                }
                .buttonStyle(.bordered)

                if reason.canForcePreview {
                    Button {
                        Task { await appState.forcePreviewCurrentDiff() }
                    } label: {
                        Label("强制只读加载（截断前 200KB）", systemImage: "eye")
                    }
                    .buttonStyle(.bordered)
                }
            }
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func diffStats(for result: DiffSideResult) -> (added: Int, deleted: Int) {
        if result.hunks.isEmpty {
            return (result.rightHighlights.count, result.leftHighlights.count)
        }
        var added = 0
        var deleted = 0
        for hunk in result.hunks {
            for line in hunk.lines {
                switch line.kind {
                case .added: added += 1
                case .deleted: deleted += 1
                case .context: break
                }
            }
        }
        return (added, deleted)
    }

    private func jumpToHunk(offset: Int, in hunks: [DiffHunk]) {
        guard !hunks.isEmpty else { return }
        let nextIndex = (currentHunkIndex + offset + hunks.count) % hunks.count
        currentHunkIndex = nextIndex
        scrollToken += 1
        let targetLine = max(1, hunks[nextIndex].newStart)
        scrollTarget = SideBySideDiffScrollTarget(line: targetLine, token: scrollToken)
    }
}
