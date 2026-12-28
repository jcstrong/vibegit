import SwiftUI

struct SSHRepoConnectSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var sshConfigEntries: [SSHConfigEntry] = []
    @State private var host: String = ""
    @State private var user: String = ""
    @State private var portText: String = ""
    @State private var identityFile: String = ""
    @State private var remotePath: String = "~"

    @State private var isTestingConnection = false
    @State private var connectionResult: SSHConnectionTestResult?
    @State private var isAdding = false
    @State private var addErrorMessage: String?
    @State private var showOptionalSettings = false

    // Remote directory browser state
    @State private var showDirectoryBrowser = false
    @State private var isLoadingDirectories = false
    @State private var browserCurrentPath: String = "~"
    @State private var browserEntries: [RemoteDirectoryEntry] = []
    @State private var browserError: String?
    @State private var browserFilterText: String = ""
    @State private var pathAutoJumpTask: Task<Void, Never>?
    @State private var suppressNextPathAutoJump = false

    private var trimmedHost: String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedRemotePath: String {
        var value = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if (value.hasPrefix("\"") && value.hasSuffix("\"")) ||
           (value.hasPrefix("'") && value.hasSuffix("'")),
           value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        }
        // Support paths pasted from macOS Terminal with backslash-escaped spaces (e.g. Mobile\ Documents)
        value = value.replacingOccurrences(of: "\\ ", with: " ")
        return value
    }

    private var optionalSettingsSummary: String {
        var parts: [String] = []
        let u = user.trimmingCharacters(in: .whitespacesAndNewlines)
        if !u.isEmpty { parts.append(u) }
        if let p = parsedPort { parts.append(":\(p)") }
        if !identityFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("自定义私钥")
        }
        return parts.joined(separator: " · ")
    }

    private var filteredBrowserEntries: [RemoteDirectoryEntry] {
        let q = browserFilterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return browserEntries }
        return browserEntries.filter { $0.name.lowercased().contains(q) }
    }

    private var parsedPort: Int? {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = Int(trimmed), value > 0, value <= 65535 else {
            return nil
        }
        return value
    }

    private var currentHostConfig: SSHHostConfig {
        SSHHostConfig(
            host: trimmedHost,
            user: user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : user,
            port: parsedPort,
            identityFile: identityFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : identityFile
        )
    }

    private var canSubmit: Bool {
        !trimmedHost.isEmpty && !trimmedRemotePath.isEmpty && !isAdding
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "network")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(XcodeTheme.brandAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("通过 SSH 通道添加仓库")
                        .font(.system(size: 14, weight: .semibold))
                    Text("复用本机 OpenSSH（ControlMaster 连接复用），支持局域网与 Tailscale")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(XcodeTheme.islandHeaderSurface)

            IslandDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Quick-pick from ~/.ssh/config
                    if !sshConfigEntries.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("从 ~/.ssh/config 快速选择")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(sshConfigEntries) { entry in
                                        let isSelected = (trimmedHost == entry.alias && user.isEmpty && portText.isEmpty)
                                        Button {
                                            applyConfigEntry(entry)
                                        } label: {
                                            HStack(spacing: 5) {
                                                Image(systemName: "terminal")
                                                    .font(.system(size: 10))
                                                    .foregroundStyle(isSelected ? XcodeTheme.brandAccent : .secondary)
                                                Text(entry.alias)
                                                    .font(.system(size: 11.5, weight: .medium))
                                                    .foregroundStyle(.primary)
                                                if !entry.subtitle.isEmpty {
                                                    Text(entry.subtitle)
                                                        .font(.system(size: 10.5))
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 5)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .fill(isSelected ? XcodeTheme.selectionFill : XcodeTheme.controlFill)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .strokeBorder(
                                                        isSelected ? XcodeTheme.selectionBorder : XcodeTheme.controlBorder,
                                                        lineWidth: 1
                                                    )
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    // Host & Auth section
                    VStack(alignment: .leading, spacing: 10) {
                        fieldRow(label: "主机名 / Tailscale 地址") {
                            TextField("例如 macmini 或 100.x.y.z 或 ~/.ssh/config 别名", text: $host)
                                .textFieldStyle(.roundedBorder)
                        }

                        // Collapsible optional SSH settings
                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    showOptionalSettings.toggle()
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: showOptionalSettings ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 10)
                                    Text("可选配置（用户名、端口、私钥）")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                    if !showOptionalSettings && !optionalSettingsSummary.isEmpty {
                                        Text(optionalSettingsSummary)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(XcodeTheme.brandAccent)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(XcodeTheme.selectionFill)
                                            .clipShape(Capsule())
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if showOptionalSettings {
                                VStack(alignment: .leading, spacing: 9) {
                                    HStack(spacing: 10) {
                                        fieldRow(label: "用户名（可选）") {
                                            TextField("留空使用 SSH 配置", text: $user)
                                                .textFieldStyle(.roundedBorder)
                                        }
                                        fieldRow(label: "端口（可选）") {
                                            TextField("22", text: $portText)
                                                .textFieldStyle(.roundedBorder)
                                        }
                                        .frame(width: 110)
                                    }

                                    fieldRow(label: "私钥路径（可选）") {
                                        TextField("例如 ~/.ssh/id_ed25519（留空默认使用 ssh-agent）", text: $identityFile)
                                            .textFieldStyle(.roundedBorder)
                                    }
                                }
                                .padding(10)
                                .background(XcodeTheme.controlFill.opacity(0.5))
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                        }

                        HStack(spacing: 8) {
                            Button {
                                runConnectionTest()
                            } label: {
                                HStack(spacing: 5) {
                                    if isTestingConnection {
                                        ProgressView()
                                            .controlSize(.small)
                                            .scaleEffect(0.75)
                                    } else {
                                        Image(systemName: "bolt.horizontal.circle")
                                            .font(.system(size: 11.5))
                                    }
                                    Text(isTestingConnection ? "正在测试..." : "测试连接")
                                        .font(.system(size: 12))
                                }
                            }
                            .disabled(trimmedHost.isEmpty || isTestingConnection)

                            if let result = connectionResult {
                                HStack(spacing: 4) {
                                    Image(systemName: result.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(result.isSuccess ? Color.green : Color.red)
                                    Text(result.message)
                                        .font(.system(size: 11))
                                        .foregroundStyle(result.isSuccess ? Color.secondary : Color.red)
                                        .lineLimit(2)
                                }
                            }
                        }
                    }

                    IslandDivider()

                    // Remote Path & Directory Browser
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("远端仓库路径")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                browseRemoteDirectory(at: trimmedRemotePath.isEmpty ? "~" : trimmedRemotePath)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "folder.badge.gearshape")
                                        .font(.system(size: 11))
                                    Text("浏览远端目录")
                                        .font(.system(size: 11.5))
                                }
                            }
                            .buttonStyle(.link)
                            .disabled(trimmedHost.isEmpty || isLoadingDirectories)
                        }

                        TextField("例如 /Volumes/MacMini512GSSD/CODE/vibegit 或 ~/CODE/my-repo", text: $remotePath)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                if canSubmit {
                                    submitAddRepo()
                                }
                            }
                            .onChange(of: remotePath) { oldValue, newValue in
                                handleRemotePathChanged(from: oldValue, to: newValue)
                            }

                        if showDirectoryBrowser {
                            remoteDirectoryBrowserPanel
                        }
                    }

                    if let addErrorMessage {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(.red)
                                .font(.system(size: 12))
                            Text(addErrorMessage)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                .padding(18)
            }

            IslandDivider()

            // Footer actions
            HStack {
                Text("需先在远端开启「远程登录」并配置免密 SSH 公钥")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    submitAddRepo()
                } label: {
                    HStack(spacing: 6) {
                        if isAdding {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                        }
                        Text(isAdding ? "正在连接..." : "连接并添加")
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(XcodeTheme.islandHeaderSurface)
        }
        .frame(
            width: 560,
            height: (showDirectoryBrowser ? 560 : 340) + (showOptionalSettings ? 115 : 0)
        )
        .onAppear {
            sshConfigEntries = SSHTransport.loadUserSSHConfigEntries()
        }
        .onDisappear {
            pathAutoJumpTask?.cancel()
        }
    }

    @ViewBuilder
    private func fieldRow<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private var remoteDirectoryBrowserPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Quick-jump shortcuts for macOS volumes, iCloud Drive, Home, and Root
            HStack(spacing: 6) {
                quickJumpButton(title: "主目录", icon: "house", target: "~")
                quickJumpButton(title: "外置盘 (/Volumes)", icon: "externaldrive", target: "/Volumes")
                quickJumpButton(title: "iCloud", icon: "icloud", target: "~/Library/Mobile Documents")
                quickJumpButton(title: "根目录 /", icon: "internaldrive", target: "/")
                Spacer()
            }

            HStack(spacing: 6) {
                Button {
                    let parent = (browserCurrentPath as NSString).deletingLastPathComponent
                    browseRemoteDirectory(at: parent.isEmpty ? "/" : parent)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(browserCurrentPath == "/" || isLoadingDirectories)
                .help("返回上一级目录")

                Text(browserCurrentPath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(browserCurrentPath)

                Spacer()

                if isLoadingDirectories {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                }

                Button("选定当前目录") {
                    setRemotePathFromBrowser(browserCurrentPath)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoadingDirectories)
            }

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                TextField("筛选当前目录下的文件夹...", text: $browserFilterText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                if !browserFilterText.isEmpty {
                    Button {
                        browserFilterText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(XcodeTheme.islandSurface)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(XcodeTheme.controlBorder, lineWidth: 1)
            )

            if let browserError {
                Text(browserError)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .padding(.vertical, 4)
            } else if filteredBrowserEntries.isEmpty && !isLoadingDirectories {
                Text(browserEntries.isEmpty ? "当前目录下没有子文件夹" : "无匹配的子文件夹")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(filteredBrowserEntries) { entry in
                            HStack(spacing: 6) {
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(XcodeTheme.brandAccent)
                                Text(entry.name)
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button("选择") {
                                    let base = browserCurrentPath == "/" ? "" : browserCurrentPath
                                    setRemotePathFromBrowser("\(base)/\(entry.name)")
                                }
                                .buttonStyle(.borderless)
                                .font(.system(size: 11))
                                .foregroundStyle(XcodeTheme.brandAccent)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                let base = browserCurrentPath == "/" ? "" : browserCurrentPath
                                let nextPath = "\(base)/\(entry.name)"
                                setRemotePathFromBrowser(nextPath)
                                browseRemoteDirectory(at: nextPath)
                            }
                        }
                    }
                    .padding(4)
                }
                .frame(height: 185)
                .background(XcodeTheme.islandSurface)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(XcodeTheme.controlBorder, lineWidth: 1)
                )
            }
        }
        .padding(10)
        .background(XcodeTheme.controlFill.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func quickJumpButton(title: String, icon: String, target: String) -> some View {
        Button {
            browseRemoteDirectory(at: target)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10))
                Text(title)
                    .font(.system(size: 11))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(XcodeTheme.islandSurface)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(XcodeTheme.controlBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(trimmedHost.isEmpty || isLoadingDirectories)
    }

    private func applyConfigEntry(_ entry: SSHConfigEntry) {
        host = entry.alias
        user = ""
        portText = ""
        identityFile = ""
        connectionResult = nil
        addErrorMessage = nil
    }

    private func runConnectionTest() {
        let hostConfig = currentHostConfig
        guard !hostConfig.host.isEmpty else { return }
        isTestingConnection = true
        connectionResult = nil
        addErrorMessage = nil
        Task {
            let result = await appState.testSSHConnection(host: hostConfig)
            isTestingConnection = false
            connectionResult = result
            if result.isSuccess, let home = result.homeDirectory, trimmedRemotePath == "~" || trimmedRemotePath.isEmpty {
                setRemotePathFromBrowser(home)
            }
        }
    }

    private func setRemotePathFromBrowser(_ newPath: String) {
        suppressNextPathAutoJump = true
        remotePath = newPath
    }

    private func handleRemotePathChanged(from oldValue: String, to newValue: String) {
        if suppressNextPathAutoJump {
            suppressNextPathAutoJump = false
            return
        }
        pathAutoJumpTask?.cancel()

        guard !trimmedHost.isEmpty else { return }
        let candidate = trimmedRemotePath
        guard candidate.hasPrefix("/") || candidate == "~" || candidate.hasPrefix("~/") else {
            return
        }
        guard candidate != browserCurrentPath else { return }

        // Paste typically changes the string length by multiple characters at once
        let looksLikePaste = abs(newValue.count - oldValue.count) >= 3
        guard looksLikePaste || showDirectoryBrowser else { return }

        let delayNs: UInt64 = looksLikePaste ? 220_000_000 : 450_000_000
        pathAutoJumpTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled else { return }
            browseRemoteDirectory(at: candidate, updateRemotePathField: false)
        }
    }

    private func browseRemoteDirectory(at path: String, updateRemotePathField: Bool = true) {
        let hostConfig = currentHostConfig
        guard !hostConfig.host.isEmpty else { return }
        showDirectoryBrowser = true
        isLoadingDirectories = true
        browserError = nil
        browserFilterText = ""
        Task {
            do {
                let (resolved, entries) = try await appState.listRemoteDirectories(host: hostConfig, path: path)
                browserCurrentPath = resolved
                browserEntries = entries
                if updateRemotePathField {
                    setRemotePathFromBrowser(resolved)
                }
            } catch {
                browserError = error.localizedDescription
            }
            isLoadingDirectories = false
        }
    }

    private func submitAddRepo() {
        let hostConfig = currentHostConfig
        let targetPath = trimmedRemotePath
        guard !hostConfig.host.isEmpty, !targetPath.isEmpty else { return }
        isAdding = true
        addErrorMessage = nil
        Task {
            let addedID = await appState.addSSHRepo(
                host: hostConfig,
                remotePath: targetPath,
                selectAfterAdd: true,
                persist: true
            )
            isAdding = false
            if addedID != nil {
                dismiss()
            } else {
                addErrorMessage = appState.errorMessage ?? "无法连接到远端 SSH 仓库，请检查主机名、免密配置和路径。"
            }
        }
    }
}
