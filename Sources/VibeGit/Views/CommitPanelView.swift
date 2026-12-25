import SwiftUI
import AppKit

struct CommitPanelView: View {
    @Environment(AppState.self) private var appState
    @State private var viewMode: FileListViewMode = .tree
    @FocusState private var isCommitMessageFocused: Bool

    private var selectedWorkingPath: String? {
        if case let .workingFile(file) = appState.diffTarget {
            return file.path
        }
        return nil
    }

    private var subjectLineLength: Int {
        let firstLine = appState.commitMessage.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        return firstLine.count
    }

    private var subjectCounterColor: Color {
        if subjectLineLength > 72 { return .red }
        if subjectLineLength > 50 { return .orange }
        return .secondary
    }

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("提交 (\(appState.workingChanges.count))")
                    .font(XcodeTheme.panelHeader)
                    .lineLimit(1)

                Spacer()

                Picker("", selection: $viewMode) {
                    ForEach(FileListViewMode.allCases, id: \.self) { mode in
                        Image(systemName: mode.systemImage)
                            .help(mode.helpText)
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 56)

                Button("全选") { appState.setAllChecked(true) }
                    .buttonStyle(.borderless)
                    .font(XcodeTheme.toolbarControl)
                Button("全不选") { appState.setAllChecked(false) }
                    .buttonStyle(.borderless)
                    .font(XcodeTheme.toolbarControl)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if appState.isCherryPickInProgress {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text("Cherry-Pick 冲突处理中")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    Button("继续") {
                        Task { await appState.continueCherryPick() }
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderedProminent)
                    .disabled(appState.isCherryPicking)
                    .help("解决冲突后暂存并执行 git cherry-pick --continue")

                    Button("中止") {
                        Task { await appState.abortCherryPick() }
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                    .disabled(appState.isCherryPicking)
                    .help("执行 git cherry-pick --abort 放弃本次 Cherry-Pick")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.12))

                Divider()
            }

            PersistentSplitView(
                axis: .vertical,
                autosaveName: "commit.treeComposer",
                resetToken: appState.layoutResetToken,
                firstSpec: SplitPaneSpec(
                    minSize: 100,
                    defaultSizing: .flexible,
                    holdingPriority: .defaultLow
                ),
                secondSpec: SplitPaneSpec(
                    minSize: 135,
                    maxSize: 360,
                    defaultSizing: .fixed(160),
                    holdingPriority: .defaultHigh
                )
            ) {
                // Top: Working tree changes (~68% by default, absorbs extra vertical height)
                Group {
                    if appState.activeRepo?.isGitRepo == false {
                        VStack(spacing: 6) {
                            Spacer()
                            Text("当前文件夹未初始化 Git 仓库")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Text("可在右侧点击 git init 进行初始化")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .textBackgroundColor))
                    } else if appState.workingChanges.isEmpty {
                        VStack(spacing: 6) {
                            Spacer()
                            Text("工作区干净，暂无未提交更改")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .textBackgroundColor))
                    } else {
                        ChangeFileTreeView(
                            files: appState.workingChanges,
                            viewMode: viewMode,
                            isWorkingTree: true,
                            selectedFilePath: selectedWorkingPath,
                            installedEditors: appState.installedEditors,
                            defaultEditorName: appState.defaultExternalEditor.name,
                            onSelectFile: { file in
                                appState.requestNavigationWithUnsavedGuard {
                                    await appState.openWorkingDiff(for: file)
                                }
                            },
                            onDoubleClickFile: { file in
                                guard file.status != .deleted else { return }
                                if appState.doubleClickOpensExternal {
                                    appState.openInExternalEditor(relativePath: file.path)
                                } else {
                                    appState.requestNavigationWithUnsavedGuard {
                                        await appState.openWorkingDiff(for: file, preferredMode: .sourceOnly)
                                    }
                                }
                            },
                            onOpenInBuiltInEditor: { file in
                                guard file.status != .deleted else { return }
                                appState.requestNavigationWithUnsavedGuard {
                                    await appState.openWorkingDiff(for: file, preferredMode: .sourceOnly)
                                }
                            },
                            onOpenInExternalEditor: { file, editor in
                                appState.openInExternalEditor(relativePath: file.path, editor: editor)
                            },
                            onRevealInFinder: { file in
                                appState.revealInFinder(relativePath: file.path)
                            },
                            onToggleFileCheck: { path in
                                appState.toggleFileCheck(path: path)
                            },
                            onSetPathsChecked: { paths, checked in
                                appState.setPathsChecked(paths, checked: checked)
                            },
                            onDiscardFile: { file in
                                appState.requestDiscardFile(file)
                            }
                        )
                    }
                }
            } second: {
                // Bottom: Compact resizable multiline commit composer (~160pt default)
                VStack(alignment: .leading, spacing: 6) {
                    let checkedCount = appState.workingChanges.filter(\.isChecked).count
                    HStack(spacing: 6) {
                        Toggle("Amend", isOn: Binding(
                            get: { appState.isAmend },
                            set: { appState.setAmend($0) }
                        ))
                        .toggleStyle(.checkbox)
                        .font(XcodeTheme.toolbarControl)
                        .help(appState.shortcutManager.tooltip("修正最近一次提交 (git commit --amend)", for: .toggleAmend))

                        AIGitButton(
                            title: "AI",
                            systemImage: AIPromptOperation.commitMessage.systemImage,
                            isRunning: appState.isGeneratingCommitMessage,
                            style: .standard,
                            helpText: appState.shortcutManager.tooltip("根据已勾选的变更生成 Git 提交信息", for: .generateCommitMessage)
                        ) {
                            appState.generateCommitMessage()
                        }
                        .disabled(
                            !appState.isGeneratingCommitMessage &&
                            (appState.activeRepo == nil || (!appState.isAmend && checkedCount == 0))
                        )

                        Spacer()

                        if subjectLineLength > 0 {
                            Text("\(subjectLineLength)字")
                                .font(XcodeTheme.monoBadge)
                                .foregroundStyle(subjectCounterColor)
                                .help("首行摘要字符数（建议 50~72 字符以内）")
                        }

                        Text("已选 \(checkedCount)")
                            .font(XcodeTheme.sidebarSecondary)
                            .foregroundStyle(.secondary)
                    }

                    TextEditor(text: $state.commitMessage)
                        .font(XcodeTheme.commitInputFont(codeFontSize: appState.editorFontSize))
                        .lineSpacing(3)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(XcodeTheme.editorBackgroundColor)
                        .frame(minHeight: 68, maxHeight: .infinity)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(Color.secondary.opacity(0.28), lineWidth: 1)
                        )
                        .focused($isCommitMessageFocused)
                        .onChange(of: appState.commitMessageFocusToken) { _, _ in
                            isCommitMessageFocused = true
                        }

                    HStack(spacing: 6) {
                        Button("提交") {
                            Task { await appState.performCommit() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!appState.canCommit)
                        .help(appState.shortcutManager.tooltip("提交已勾选更改（提交信息为空时自动生成并提交）", for: .commit))

                        Button("提交并推送") {
                            Task { await appState.performCommitAndPush() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!appState.canCommit || appState.isRemoteOperating)
                        .help(appState.shortcutManager.tooltip("提交并推送到远程（提交信息为空时自动生成并提交）", for: .commitAndPush))

                        Spacer()
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .controlBackgroundColor))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
