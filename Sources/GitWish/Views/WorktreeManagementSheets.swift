import SwiftUI
import AppKit

// MARK: - Create Worktree Sheet

struct WorktreeCreateSheetView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case newBranch
        case existingBranch

        var id: String { rawValue }
        var title: String {
            switch self {
            case .newBranch: return "新建分支"
            case .existingBranch: return "检出已有分支"
            }
        }
    }

    @Environment(AppState.self) private var appState
    @Environment(AppCoordinator.self) private var coordinator: AppCoordinator?
    @Environment(\.dismiss) private var dismiss

    let request: WorktreeCreateRequest

    @State private var mode: Mode = .newBranch
    @State private var baseBranch: String = ""
    @State private var newBranchName: String = ""
    @State private var selectedExistingBranchID: String = ""
    @State private var destinationPath: String = ""
    @State private var hasManuallyEditedPath: Bool = false
    @State private var switchAfterCreate: Bool = true
    @State private var openInNewWindow: Bool = false
    @State private var isSubmitting: Bool = false
    @State private var inlineError: String?

    private var mainRepoPath: String {
        appState.activePrimaryRepoPath() ?? appState.activeRepo?.path ?? ""
    }

    private var occupiedBranchNames: Set<String> {
        Set(appState.worktreeStatuses.filter { !$0.info.isDetached }.map { $0.info.branch })
    }

    private var localBranches: [BranchInfo] {
        appState.branches.filter { !$0.isRemote }
    }

    private var remoteBranches: [BranchInfo] {
        appState.branches.filter(\.isRemote)
    }

    private var availableExistingBranches: [BranchInfo] {
        appState.branches.filter { branch in
            if branch.isRemote { return true }
            return !occupiedBranchNames.contains(branch.name)
        }
    }

    private var selectedExistingBranch: BranchInfo? {
        appState.branches.first(where: { $0.id == selectedExistingBranchID })
    }

    private var canSubmit: Bool {
        guard !isSubmitting else { return false }
        let dest = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dest.isEmpty else { return false }

        switch mode {
        case .newBranch:
            let name = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
            return !name.isEmpty && !name.hasPrefix("-") && !name.contains(where: \.isWhitespace)
        case .existingBranch:
            guard let branch = selectedExistingBranch else { return false }
            if !branch.isRemote && occupiedBranchNames.contains(branch.name) {
                return false
            }
            return true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "plus.square.on.square")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(XcodeTheme.brandAccent)
                VStack(alignment: .leading, spacing: 1) {
                    Text("新建 Worktree")
                        .font(.headline)
                    Text("在独立目录中检出分支，方便并行开发与独立 Agent 会话")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Picker("模式", selection: $mode) {
                ForEach(Mode.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if mode == .newBranch {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("新分支名称")
                            .font(.subheadline.weight(.medium))
                        TextField("例如：feat/worktree-ui", text: $newBranchName)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5, design: .monospaced))
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("基于分支 / 提交")
                            .font(.subheadline.weight(.medium))
                        Picker("基准分支", selection: $baseBranch) {
                            ForEach(localBranches) { branch in
                                Text(branch.name).tag(branch.name)
                            }
                            if !remoteBranches.isEmpty {
                                Divider()
                                ForEach(remoteBranches) { branch in
                                    Text(branch.name).tag(branch.name)
                                }
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("选择要检出的分支")
                        .font(.subheadline.weight(.medium))
                    Picker("分支", selection: $selectedExistingBranchID) {
                        ForEach(localBranches) { branch in
                            let occupied = occupiedBranchNames.contains(branch.name)
                            Text(occupied ? "\(branch.name)（已被其他 Worktree 占用）" : branch.name)
                                .tag(branch.id)
                        }
                        if !remoteBranches.isEmpty {
                            Divider()
                            ForEach(remoteBranches) { branch in
                                Text(branch.name).tag(branch.id)
                            }
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if let branch = selectedExistingBranch, !branch.isRemote, occupiedBranchNames.contains(branch.name) {
                        Label("该本地分支已被其他 Worktree 检出，请选择其他分支或新建分支。", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("目标目录路径")
                    .font(.subheadline.weight(.medium))
                HStack(spacing: 6) {
                    TextField("/path/to/worktree", text: $destinationPath)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                        .onChange(of: destinationPath) { _, newValue in
                            if !newValue.isEmpty && newValue != suggestedPathForCurrentSelection() {
                                hasManuallyEditedPath = true
                            }
                        }

                    if appState.activeRepo?.isRemote != true {
                        Button("选择位置...") {
                            chooseDirectory()
                        }
                    }
                }
                Text("父目录不存在时将自动创建")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle("创建后立即切换到该 Worktree", isOn: $switchAfterCreate)
                    .toggleStyle(.checkbox)
                    .disabled(openInNewWindow)
                Toggle("创建后在新窗口中打开", isOn: $openInNewWindow)
                    .toggleStyle(.checkbox)
            }
            .font(.subheadline)

            if let inlineError {
                Label(inlineError, systemImage: "xmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    submit()
                } label: {
                    if isSubmitting {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text("创建中...")
                        }
                    } else {
                        Text("创建 Worktree")
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
        }
        .padding(18)
        .frame(width: 470)
        .onAppear {
            configureInitialState()
        }
        .onChange(of: mode) { _, _ in
            inlineError = nil
            refreshSuggestedPathIfNeeded()
        }
        .onChange(of: newBranchName) { _, _ in
            inlineError = nil
            refreshSuggestedPathIfNeeded()
        }
        .onChange(of: selectedExistingBranchID) { _, _ in
            inlineError = nil
            refreshSuggestedPathIfNeeded()
        }
    }

    private func configureInitialState() {
        let initialBase = request.initialBaseBranch
            ?? appState.activeRepo?.branch
            ?? localBranches.first?.name
            ?? ""
        baseBranch = initialBase

        if let existing = request.initialExistingBranch {
            mode = .existingBranch
            selectedExistingBranchID = existing.id
        } else if let firstAvailable = availableExistingBranches.first {
            selectedExistingBranchID = firstAvailable.id
        }

        hasManuallyEditedPath = false
        refreshSuggestedPathIfNeeded()
    }

    private func suggestedPathForCurrentSelection() -> String {
        let seedName: String
        switch mode {
        case .newBranch:
            let trimmed = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
            seedName = trimmed.isEmpty ? "new-worktree" : trimmed
        case .existingBranch:
            if let branch = selectedExistingBranch {
                if branch.isRemote, let slash = branch.name.firstIndex(of: "/") {
                    seedName = String(branch.name[branch.name.index(after: slash)...])
                } else {
                    seedName = branch.name
                }
            } else {
                seedName = "new-worktree"
            }
        }
        return WorktreePathHelper.suggestedDirectoryPath(mainRepoPath: mainRepoPath, branchName: seedName)
    }

    private func refreshSuggestedPathIfNeeded() {
        guard !hasManuallyEditedPath, !mainRepoPath.isEmpty else { return }
        destinationPath = suggestedPathForCurrentSelection()
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择父目录"
        if !destinationPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: destinationPath).deletingLastPathComponent()
        }
        if panel.runModal() == .OK, let selectedURL = panel.url {
            let folderName: String
            switch mode {
            case .newBranch:
                let trimmed = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
                folderName = WorktreePathHelper.sanitizeBranchForDirectory(trimmed.isEmpty ? "worktree" : trimmed)
            case .existingBranch:
                folderName = WorktreePathHelper.sanitizeBranchForDirectory(selectedExistingBranch?.name ?? "worktree")
            }
            destinationPath = selectedURL.appendingPathComponent(folderName).path
            hasManuallyEditedPath = true
        }
    }

    private func submit() {
        let dest = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dest.isEmpty else {
            inlineError = "目标目录路径不能为空"
            return
        }

        isSubmitting = true
        inlineError = nil
        let coord = coordinator
        Task {
            let ok: Bool
            switch mode {
            case .newBranch:
                ok = await appState.createWorktree(
                    destinationPath: dest,
                    newBranch: newBranchName.trimmingCharacters(in: .whitespacesAndNewlines),
                    startPoint: baseBranch.isEmpty ? nil : baseBranch,
                    switchAfterCreate: switchAfterCreate,
                    openInNewWindow: openInNewWindow,
                    coordinator: coord
                )
            case .existingBranch:
                ok = await appState.createWorktree(
                    destinationPath: dest,
                    existingBranch: selectedExistingBranch,
                    switchAfterCreate: switchAfterCreate,
                    openInNewWindow: openInNewWindow,
                    coordinator: coord
                )
            }
            isSubmitting = false
            if ok {
                dismiss()
            } else {
                inlineError = appState.errorMessage ?? "创建 Worktree 失败，请检查分支名与路径。"
            }
        }
    }
}

// MARK: - Rename Worktree Sheet

struct WorktreeRenameSheetView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let request: WorktreeRenameRequest

    @State private var newBranchName: String = ""
    @State private var isMovingDirectory: Bool = false
    @State private var newDirectoryPath: String = ""
    @State private var isAdvancedExpanded: Bool = false
    @State private var isSubmitting: Bool = false
    @State private var inlineError: String?

    private var wt: WorktreeDetailedStatus { request.worktree }

    private var branchChanged: Bool {
        guard !wt.info.isDetached else { return false }
        let trimmed = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != wt.info.branch
    }

    private var directoryChanged: Bool {
        guard !wt.info.isMain, isMovingDirectory else { return false }
        let trimmed = newDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return WorktreePathHelper.normalizePath(trimmed) != WorktreePathHelper.normalizePath(wt.info.path)
    }

    private var canSubmit: Bool {
        guard !isSubmitting else { return false }
        if !wt.info.isDetached {
            let trimmed = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("-") || trimmed.contains(where: \.isWhitespace) {
                return false
            }
        }
        return branchChanged || directoryChanged
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "pencil")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(XcodeTheme.brandAccent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(wt.info.isMain ? "重命名主分支" : "重命名 Worktree")
                        .font(.headline)
                    Text(wt.shortDisplayPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if let ownerBadge = wt.ownerKind.badgeTitle {
                    Text(ownerBadge)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(wt.ownerKind == .antigravity ? .purple : .teal)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill((wt.ownerKind == .antigravity ? Color.purple : Color.teal).opacity(0.12)))
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("分支名称 (git branch -m)")
                    .font(.subheadline.weight(.medium))

                if wt.info.isDetached {
                    Text("当前 Worktree 处于 Detached HEAD 状态，无法重命名分支。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(XcodeTheme.controlFill))
                } else {
                    TextField("新分支名", text: $newBranchName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5, design: .monospaced))

                    Label("仅修改 Git 分支名，不改变目录路径，不会影响现有 Agent 会话。", systemImage: "checkmark.shield.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            if !wt.info.isMain {
                DisclosureGroup("高级：同时移动 / 重命名目录路径", isExpanded: $isAdvancedExpanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("移动目录路径 (git worktree move)", isOn: $isMovingDirectory)
                            .toggleStyle(.checkbox)
                            .font(.subheadline)

                        if isMovingDirectory {
                            HStack(spacing: 6) {
                                TextField("新目录路径", text: $newDirectoryPath)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11.5, design: .monospaced))

                                if appState.activeRepo?.isRemote != true {
                                    Button("选择位置...") {
                                        chooseDestination()
                                    }
                                }
                            }

                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                    .font(.caption)
                                Text("修改目录路径后，Claude Code、Codex、OpenCode、Antigravity 中绑定旧路径的历史会话将无法自动匹配或继续 resume。")
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.11)))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.orange.opacity(0.32), lineWidth: 1))
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.subheadline.weight(.medium))
            }

            if let inlineError {
                Label(inlineError, systemImage: "xmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    submit()
                } label: {
                    if isSubmitting {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text("保存中...")
                        }
                    } else {
                        Text("保存更改")
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
        }
        .padding(18)
        .frame(width: 470)
        .onAppear {
            newBranchName = wt.info.isDetached ? "" : wt.info.branch
            newDirectoryPath = wt.info.path
        }
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择目标父目录"
        panel.directoryURL = URL(fileURLWithPath: wt.info.path).deletingLastPathComponent()
        if panel.runModal() == .OK, let selectedURL = panel.url {
            let folderName = WorktreePathHelper.sanitizeBranchForDirectory(
                branchChanged ? newBranchName : wt.displayName
            )
            newDirectoryPath = selectedURL.appendingPathComponent(folderName).path
        }
    }

    private func submit() {
        isSubmitting = true
        inlineError = nil
        let targetBranch = branchChanged ? newBranchName.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let targetPath = directoryChanged ? newDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines) : nil

        Task {
            let ok = await appState.renameWorktree(
                wt,
                newBranchName: targetBranch,
                newDirectoryPath: targetPath
            )
            isSubmitting = false
            if ok {
                dismiss()
            } else {
                inlineError = appState.errorMessage ?? "重命名失败，请检查分支名与目录路径。"
            }
        }
    }
}

// MARK: - Delete Worktree Confirm Sheet

struct WorktreeDeleteConfirmSheetView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let request: WorktreeDeleteRequest

    @State private var inspection: WorktreeDeleteInspection?
    @State private var isInspecting: Bool = true
    @State private var deleteLocalBranch: Bool = false
    @State private var forceDelete: Bool = false
    @State private var isDeleting: Bool = false
    @State private var inlineError: String?

    private var wt: WorktreeDetailedStatus { request.worktree }

    private var canConfirmDelete: Bool {
        guard !isInspecting, !isDeleting, let inspection else { return false }
        if inspection.requiresForceDelete && !forceDelete {
            return false
        }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "trash.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 1) {
                    Text("确认删除 Worktree？")
                        .font(.headline)
                    Text("将移除 Git worktree 记录并删除磁盘目录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            // Target Worktree summary card
            HStack(spacing: 8) {
                Image(systemName: "arrow.branch")
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(wt.branchDisplayTitle)
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        if let ownerBadge = wt.ownerKind.badgeTitle {
                            Text(ownerBadge)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(wt.ownerKind == .antigravity ? .purple : .teal)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill((wt.ownerKind == .antigravity ? Color.purple : Color.teal).opacity(0.12)))
                        }
                    }
                    Text(wt.info.path)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                Spacer()
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(XcodeTheme.controlFill))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(XcodeTheme.controlBorder, lineWidth: 1))

            // Risk Inspection Card
            if isInspecting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在检查未提交改动、运行中终端与关联 Agent 会话...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(XcodeTheme.controlFill))
            } else if let inspection {
                if inspection.hasAnyRisk {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("风险检查提示")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)

                        if inspection.dirtyCount > 0 {
                            riskRow(
                                icon: "doc.badge.ellipsis",
                                color: .red,
                                text: "存在 \(inspection.dirtyCount) 个未提交改动（强制删除后将丢失）"
                            )
                        }
                        if inspection.unmergedCommitCount > 0 {
                            riskRow(
                                icon: "arrow.triangle.branch",
                                color: .orange,
                                text: "有 \(inspection.unmergedCommitCount) 个提交尚未合并到 \(inspection.mainBranchName ?? "主分支")"
                            )
                        }
                        if inspection.activeTerminalCount > 0 || inspection.hasRunningRunConfig {
                            riskRow(
                                icon: "terminal.fill",
                                color: .orange,
                                text: "存在运行中的终端（\(inspection.activeTerminalCount) 个）或项目进程，删除前将自动关闭"
                            )
                        }
                        if wt.isExternalManaged {
                            riskRow(
                                icon: "exclamationmark.triangle.fill",
                                color: .orange,
                                text: "该 Worktree 由 \(wt.ownerKind.badgeTitle ?? "外部工具") 创建，删除后原工具中的会话将找不到工作目录"
                            )
                        }
                        if inspection.associatedSessionCount > 0 {
                            let latestSuffix: String = {
                                if let title = inspection.latestSessionTitle, !title.isEmpty {
                                    return "（最近：「\(title)」）"
                                }
                                return ""
                            }()
                            riskRow(
                                icon: "bubble.left.and.bubble.right.fill",
                                color: .orange,
                                text: "检测到 \(inspection.associatedSessionCount) 个关联 Agent 会话\(latestSuffix)，删除目录后无法在原目录继续 resume"
                            )
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.09)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.30), lineWidth: 1))
                } else {
                    Label("工作区干净且已合并，无运行中任务，可以安全删除", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.green.opacity(0.09)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.green.opacity(0.28), lineWidth: 1))
                }

                VStack(alignment: .leading, spacing: 7) {
                    if !wt.info.isDetached && wt.info.branch != "detached" {
                        VStack(alignment: .leading, spacing: 2) {
                            Toggle("同时删除本地分支「\(wt.info.branch)」", isOn: $deleteLocalBranch)
                                .toggleStyle(.checkbox)
                            if deleteLocalBranch && inspection.unmergedCommitCount > 0 {
                                Text("该分支含未合并提交，勾选后将使用 git branch -D 强制删除")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .padding(.leading, 20)
                            }
                        }
                    }

                    if inspection.requiresForceDelete {
                        Toggle("强制删除 Worktree（丢弃未提交改动 / 解除锁定）", isOn: $forceDelete)
                            .toggleStyle(.checkbox)
                            .foregroundStyle(.red)
                    }
                }
                .font(.subheadline)
            }

            if let inlineError {
                Label(inlineError, systemImage: "xmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(role: .destructive) {
                    confirmDelete()
                } label: {
                    if isDeleting {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text("删除中...")
                        }
                    } else {
                        Text("确认删除")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!canConfirmDelete)
            }
        }
        .padding(18)
        .frame(width: 480)
        .task {
            isInspecting = true
            inspection = await appState.inspectWorktreeForDeletion(wt)
            isInspecting = false
        }
    }

    private func riskRow(icon: String, color: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(color)
                .frame(width: 14)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func confirmDelete() {
        isDeleting = true
        inlineError = nil
        Task {
            let ok = await appState.deleteWorktree(
                wt,
                force: forceDelete,
                deleteLocalBranch: deleteLocalBranch
            )
            isDeleting = false
            if ok {
                dismiss()
            } else {
                inlineError = appState.errorMessage ?? "删除 Worktree 失败，请重试。"
            }
        }
    }
}
