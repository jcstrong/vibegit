import SwiftUI
import AppKit

struct RepoSidebarView: View {
    @Environment(AppState.self) private var appState
    @State private var isDropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("仓库 & Worktrees")
                    .font(XcodeTheme.panelHeader)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("⌘1-9")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            List(selection: Binding(
                get: { appState.activeRepoID },
                set: { newID in
                    if let newID, newID != appState.activeRepoID {
                        appState.requestNavigationWithUnsavedGuard {
                            await appState.selectRepo(id: newID)
                        }
                    }
                }
            )) {
                ForEach(Array(appState.repos.enumerated()), id: \.element.id) { index, repo in
                    HStack(spacing: 6) {
                        Image(systemName: !repo.isGitRepo ? "folder.badge.questionmark" : (repo.isWorktree ? "arrow.branch" : "folder"))
                            .foregroundStyle(!repo.isGitRepo ? Color.secondary : (repo.isWorktree ? Color.orange : Color.accentColor))
                            .font(.caption)
                            .padding(.leading, repo.isWorktree ? 12 : 0)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(repo.name)
                                .font(XcodeTheme.sidebarPrimary)
                                .lineLimit(1)
                            Text(repo.branch)
                                .font(XcodeTheme.sidebarBranchMono)
                                .foregroundStyle(repo.isGitRepo ? Color.secondary : Color.orange)
                                .lineLimit(1)
                        }

                        Spacer()

                        if repo.dirtyCount > 0 {
                            Text("\(repo.dirtyCount)")
                                .font(XcodeTheme.monoBadgeBold)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.accentColor.opacity(0.18))
                                .clipShape(Capsule())
                        }
                    }
                    .padding(.vertical, 2)
                    .tag(repo.id)
                    .contextMenu {
                        if !repo.isWorktree {
                            Button("移除仓库") {
                                Task { await appState.removeRepo(id: repo.id) }
                            }
                        }
                        Button("在 Finder 中显示") {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: repo.path)
                        }
                    }
                    .help("\(repo.path)\n快捷键: ⌘\(index + 1)")
                }
            }
            .listStyle(.sidebar)

            Divider()
            Text("支持 ⌘/⇧ 多选或拖入多个文件夹")
                .font(XcodeTheme.sidebarSecondary)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.accentColor, lineWidth: isDropTargeted ? 2 : 0)
                .padding(2)
        )
        .dropDestination(for: URL.self) { items, _ in
            let dirs = items.filter { url in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            }
            guard !dirs.isEmpty else { return false }
            Task {
                await appState.addRepos(urls: dirs)
            }
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
    }
}
