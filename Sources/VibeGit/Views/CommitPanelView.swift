import SwiftUI
import AppKit

struct CommitPanelView: View {
    @Environment(AppState.self) private var appState
    @State private var viewMode: FileListViewMode = .tree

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
                Text("提交 (\(appState.workingChanges.count) 个更改)")
                    .font(.caption.weight(.semibold))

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
                    .font(.caption)
                Button("全不选") { appState.setAllChecked(false) }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            VSplitView {
                // Top: Working tree changes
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
                    } else if appState.workingChanges.isEmpty {
                        VStack(spacing: 6) {
                            Spacer()
                            Text("工作区干净，暂无未提交更改")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                                Task { await appState.revertFile(file) }
                            }
                        )
                    }
                }
                .frame(minHeight: 80, idealHeight: 165, maxHeight: .infinity)

                // Bottom: Resizable Multiline Commit Composer
                VStack(alignment: .leading, spacing: 6) {
                    let checkedCount = appState.workingChanges.filter(\.isChecked).count
                    HStack(spacing: 8) {
                        Toggle("修正 (Amend)", isOn: Binding(
                            get: { appState.isAmend },
                            set: { appState.setAmend($0) }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.caption)

                        Button {
                            appState.generateCommitMessage()
                        } label: {
                            if appState.isGeneratingCommitMessage {
                                HStack(spacing: 4) {
                                    ProgressView()
                                        .controlSize(.mini)
                                    Text("取消")
                                }
                            } else {
                                Label("AI 生成", systemImage: "sparkles")
                            }
                        }
                        .font(.caption)
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                        .help(appState.isGeneratingCommitMessage ? "点击取消生成" : "根据已勾选的变更生成 Git 提交信息")
                        .disabled(
                            !appState.isGeneratingCommitMessage &&
                            (appState.activeRepo == nil || (!appState.isAmend && checkedCount == 0))
                        )

                        Spacer()

                        if subjectLineLength > 0 {
                            Text("首行 \(subjectLineLength) 字")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(subjectCounterColor)
                                .help("建议首行摘要控制在 50~72 字符以内")
                        }

                        Text("已勾选 \(checkedCount)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    TextEditor(text: $state.commitMessage)
                        .font(.system(size: 12, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor))
                        .frame(minHeight: 72, idealHeight: 110, maxHeight: .infinity)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(Color.secondary.opacity(0.28), lineWidth: 1)
                        )

                    HStack {
                        Button("提交 (Commit)") {
                            Task { await appState.performCommit() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(
                            appState.activeRepo == nil ||
                            appState.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                            (!appState.isAmend && appState.workingChanges.filter(\.isChecked).isEmpty)
                        )
                        Spacer()
                    }
                }
                .padding(8)
                .background(Color(nsColor: .controlBackgroundColor))
                .frame(minHeight: 138, idealHeight: 170)
            }
        }
    }
}
