import Foundation
import Testing
@testable import VibeGit

@Suite("SSH Remote Repository Tests")
struct SSHTransportTests {
    @Test("POSIX shell escaping safely handles quotes, spaces, and special characters")
    func shellEscaping() {
        #expect(SSHTransport.shellEscape("") == "''")
        #expect(SSHTransport.shellEscape("simple") == "'simple'")
        #expect(SSHTransport.shellEscape("/Volumes/Mac Mini/my repo") == "'/Volumes/Mac Mini/my repo'")
        #expect(SSHTransport.shellEscape("it's a test") == "'it'\\''s a test'")
        #expect(SSHTransport.shellEscape("$(rm -rf /)") == "'$(rm -rf /)'")
    }

    @Test("Remote path expression expands leading tilde while escaping rest")
    func remotePathExpression() {
        #expect(SSHTransport.remotePathExpression("~") == "\"$HOME\"")
        #expect(SSHTransport.remotePathExpression("~/CODE/my app") == "\"$HOME\"/'CODE/my app'")
        #expect(SSHTransport.remotePathExpression("/Volumes/MacMini/CODE/vibegit") == "'/Volumes/MacMini/CODE/vibegit'")
        #expect(
            SSHTransport.remotePathExpression("/Users/chenjun/Library/Mobile Documents/iCloud~md~obsidian/Documents/Hearth")
                == "'/Users/chenjun/Library/Mobile Documents/iCloud~md~obsidian/Documents/Hearth'"
        )
    }

    @Test("Friendly SSH error surfaces macOS Full Disk Access guidance for Operation not permitted")
    func friendlySSHErrorOperationNotPermitted() {
        let msg = SSHTransport.friendlySSHError("cd: /Volumes/SSD: Operation not permitted", exitCode: 1)
        #expect(msg.contains("允许远程用户完全访问磁盘"))
    }

    @Test("Base SSH arguments include ControlMaster multiplexing and safety timeouts")
    func baseSSHArguments() {
        let host = SSHHostConfig(host: "macmini", user: "jun", port: 2222, identityFile: "~/.ssh/id_ed25519")
        let nonInteractive = SSHTransport.baseSSHArguments(for: host, interactiveTTY: false)
        #expect(nonInteractive.contains("BatchMode=yes"))
        #expect(nonInteractive.contains("ControlMaster=auto"))
        #expect(nonInteractive.contains("ControlPersist=600"))
        #expect(nonInteractive.contains("ControlPath=/tmp/vg-ssh-%C"))
        #expect(nonInteractive.contains("-p"))
        #expect(nonInteractive.contains("2222"))
        #expect(nonInteractive.contains("-i"))
        #expect(nonInteractive.last == "jun@macmini")

        let ttyArgs = SSHTransport.baseSSHArguments(for: host, interactiveTTY: true)
        #expect(ttyArgs.contains("-t"))
        #expect(!ttyArgs.contains("BatchMode=yes"))
    }

    @Test("SSH config parser extracts concrete host aliases and skips wildcards")
    func parseSSHConfig() {
        let sample = """
        # Global defaults
        Host *
            ServerAliveInterval 60

        Host macmini
            HostName 100.88.12.34
            User jun
            Port 2200
            IdentityFile ~/.ssh/id_ed25519

        Host prod-box staging-box
            HostName 100.99.1.2
            User deploy

        Host *.internal
            User ops
        """

        let entries = SSHTransport.parseSSHConfig(content: sample)
        #expect(entries.count == 3)
        #expect(entries[0].alias == "macmini")
        #expect(entries[0].hostName == "100.88.12.34")
        #expect(entries[0].user == "jun")
        #expect(entries[0].port == 2200)
        #expect(entries[0].identityFile == "~/.ssh/id_ed25519")
        #expect(entries[1].alias == "prod-box")
        #expect(entries[1].user == "deploy")
        #expect(entries[2].alias == "staging-box")
        #expect(entries[2].hostName == "100.99.1.2")
    }

    @Test("RepoLocation builds backward-compatible local IDs and unique SSH storage IDs")
    func repoLocationIdentity() {
        let local = RepoLocation.local(path: "/Users/jun/repo")
        #expect(!local.isRemote)
        #expect(local.storageID == "/Users/jun/repo")
        #expect(local.displayPath == "/Users/jun/repo")

        let host = SSHHostConfig(host: "macmini", user: "jun", port: 22)
        let remote = RepoLocation.ssh(host: host, remotePath: "/Volumes/MacMini512GSSD/CODE/vibegit")
        #expect(remote.isRemote)
        #expect(remote.storageID == "ssh://jun@macmini/Volumes/MacMini512GSSD/CODE/vibegit")
        #expect(remote.displayPath == "jun@macmini:/Volumes/MacMini512GSSD/CODE/vibegit")
        #expect(remote.lastPathComponent == "vibegit")

        let customPortHost = SSHHostConfig(host: "macmini", user: nil, port: 2222)
        let remoteCustomPort = RepoLocation.ssh(host: customPortHost, remotePath: "/tmp/demo")
        #expect(remoteCustomPort.storageID == "ssh://macmini:2222/tmp/demo")
    }

    @Test("RepoHierarchyBuilder matches SSH host labels and 'ssh' keyword in search")
    func repoHierarchyMatchesSSH() {
        let host = SSHHostConfig(host: "macmini-tailscale", user: "jun")
        let remoteItem = RepoItem(
            name: "vibegit",
            path: "/Volumes/SSD/vibegit",
            location: .ssh(host: host, remotePath: "/Volumes/SSD/vibegit"),
            branch: "main",
            dirtyCount: 2,
            worktrees: [],
            isWorktree: false,
            parentRepoPath: nil
        )
        let localItem = RepoItem(
            name: "other",
            path: "/Users/jun/other",
            branch: "main",
            dirtyCount: 0,
            worktrees: [],
            isWorktree: false,
            parentRepoPath: nil
        )

        let byHost = RepoHierarchyBuilder.buildTree(from: [remoteItem, localItem], searchQuery: "macmini")
        #expect(byHost.count == 1)
        #expect(byHost[0].id == remoteItem.id)

        let byProtocol = RepoHierarchyBuilder.buildTree(from: [remoteItem, localItem], searchQuery: "ssh")
        #expect(byProtocol.count == 1)
        #expect(byProtocol[0].id == remoteItem.id)
    }

    @Test("SavedSSHRepoRecord round-trips cleanly via Codable")
    func savedSSHRecordCodable() throws {
        let record = SavedSSHRepoRecord(
            host: SSHHostConfig(host: "macmini", user: "jun", port: 2222, identityFile: "~/.ssh/id_ed25519"),
            remotePath: "/Volumes/MacMini512GSSD/CODE/vibegit",
            workspaceRootPath: nil
        )
        let data = try JSONEncoder().encode([record])
        let decoded = try JSONDecoder().decode([SavedSSHRepoRecord].self, from: data)
        #expect(decoded == [record])
    }
}
