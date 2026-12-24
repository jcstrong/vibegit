import SwiftUI
import AppKit

struct CommitLogTableView: NSViewRepresentable {
    let commits: [CommitEntry]
    let unpushedCommitHashes: Set<String>
    let selectedCommitID: String?
    let selectionSyncToken: Int
    var canUndoHeadCommit: Bool = false
    var onSelectCommit: (String) -> Void
    var onUndoHeadCommit: ((CommitEntry) -> Void)?
    var onCherryPickCommit: ((CommitEntry, Bool) -> Void)?
    var onNearBottom: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let tableView = NSTableView()
        tableView.headerView = nil
        tableView.rowHeight = XcodeTheme.logRowHeight
        tableView.intercellSpacing = NSSize(width: 6, height: 0)
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.selectionHighlightStyle = .regular
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator

        let subjectCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("subject"))
        subjectCol.minWidth = 120
        subjectCol.width = 300
        subjectCol.resizingMask = .autoresizingMask
        tableView.addTableColumn(subjectCol)

        let authorCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("author"))
        authorCol.width = 74
        authorCol.minWidth = 56
        authorCol.maxWidth = 120
        authorCol.resizingMask = .userResizingMask
        tableView.addTableColumn(authorCol)

        let dateCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("date"))
        dateCol.width = 76
        dateCol.minWidth = 60
        dateCol.maxWidth = 110
        dateCol.resizingMask = .userResizingMask
        tableView.addTableColumn(dateCol)

        let hashCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("hash"))
        hashCol.width = 58
        hashCol.minWidth = 52
        hashCol.maxWidth = 72
        hashCol.resizingMask = .userResizingMask
        tableView.addTableColumn(hashCol)

        let menu = NSMenu()
        menu.delegate = context.coordinator
        tableView.menu = menu

        scrollView.documentView = tableView
        context.coordinator.tableView = tableView
        context.coordinator.scrollView = scrollView
        context.coordinator.installScrollObserver()
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        let needsReload = context.coordinator.commits != commits ||
            context.coordinator.unpushedCommitHashes != unpushedCommitHashes
        context.coordinator.commits = commits
        context.coordinator.unpushedCommitHashes = unpushedCommitHashes

        guard let tableView = context.coordinator.tableView else { return }
        if needsReload {
            tableView.reloadData()
        }

        if let targetID = selectedCommitID,
           let row = commits.firstIndex(where: { $0.id == targetID }) {
            if tableView.selectedRow != row {
                context.coordinator.isProgrammaticSelection = true
                tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                context.coordinator.isProgrammaticSelection = false
            }
        } else if tableView.selectedRow != -1 {
            context.coordinator.isProgrammaticSelection = true
            tableView.deselectAll(nil)
            context.coordinator.isProgrammaticSelection = false
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource, NSMenuDelegate {
        var parent: CommitLogTableView
        var commits: [CommitEntry] = []
        var unpushedCommitHashes: Set<String> = []
        weak var tableView: NSTableView?
        weak var scrollView: NSScrollView?
        var isProgrammaticSelection = false
        nonisolated(unsafe) private var scrollObserver: NSObjectProtocol?

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let tableView else { return }
            let row = tableView.clickedRow
            guard row >= 0 && row < commits.count else { return }
            let commit = commits[row]

            let copyHash = NSMenuItem(title: "复制 Hash (\(commit.shortHash))", action: #selector(copyClickedCommitHash(_:)), keyEquivalent: "")
            copyHash.target = self
            copyHash.representedObject = commit.hash
            menu.addItem(copyHash)

            if parent.onCherryPickCommit != nil {
                menu.addItem(.separator())
                let cherryPickItem = NSMenuItem(
                    title: "Cherry-Pick 到当前分支",
                    action: #selector(cherryPickCommitAction(_:)),
                    keyEquivalent: ""
                )
                cherryPickItem.target = self
                cherryPickItem.representedObject = commit
                menu.addItem(cherryPickItem)

                let cherryPickNoCommitItem = NSMenuItem(
                    title: "Cherry-Pick（仅应用更改，不自动提交）",
                    action: #selector(cherryPickNoCommitAction(_:)),
                    keyEquivalent: ""
                )
                cherryPickNoCommitItem.target = self
                cherryPickNoCommitItem.representedObject = commit
                menu.addItem(cherryPickNoCommitItem)
            }

            if row == 0 && parent.canUndoHeadCommit && parent.onUndoHeadCommit != nil {
                menu.addItem(.separator())
                let undoItem = NSMenuItem(
                    title: "撤销此提交（保留更改到工作区）",
                    action: #selector(undoHeadCommitAction(_:)),
                    keyEquivalent: ""
                )
                undoItem.target = self
                undoItem.representedObject = commit
                menu.addItem(undoItem)
            }
        }

        @objc private func copyClickedCommitHash(_ sender: NSMenuItem) {
            guard let hash = sender.representedObject as? String else { return }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(hash, forType: .string)
        }

        @objc private func cherryPickCommitAction(_ sender: NSMenuItem) {
            guard let commit = sender.representedObject as? CommitEntry else { return }
            parent.onCherryPickCommit?(commit, false)
        }

        @objc private func cherryPickNoCommitAction(_ sender: NSMenuItem) {
            guard let commit = sender.representedObject as? CommitEntry else { return }
            parent.onCherryPickCommit?(commit, true)
        }

        @objc private func undoHeadCommitAction(_ sender: NSMenuItem) {
            guard let commit = sender.representedObject as? CommitEntry else { return }
            parent.onUndoHeadCommit?(commit)
        }

        init(_ parent: CommitLogTableView) {
            self.parent = parent
            self.commits = parent.commits
            self.unpushedCommitHashes = parent.unpushedCommitHashes
        }

        deinit {
            if let scrollObserver {
                NotificationCenter.default.removeObserver(scrollObserver)
            }
        }

        func installScrollObserver() {
            guard let clipView = scrollView?.contentView else { return }
            clipView.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clipView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.checkNearBottom()
                }
            }
        }

        private func checkNearBottom() {
            guard let scrollView, let docView = scrollView.documentView, !commits.isEmpty else { return }
            let visibleRect = scrollView.contentView.bounds
            let docHeight = docView.bounds.height
            guard docHeight > 0 else { return }
            let remaining = docHeight - (visibleRect.origin.y + visibleRect.height)
            if remaining < 240 {
                parent.onNearBottom?()
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            commits.count
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            guard row >= 0 && row < commits.count else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("CommitLogRowView")
            let rowView = (tableView.makeView(withIdentifier: identifier, owner: nil) as? CommitLogRowView)
                ?? CommitLogRowView()
            rowView.identifier = identifier
            rowView.isUnpushed = unpushedCommitHashes.contains(commits[row].hash)
            return rowView
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0 && row < commits.count, let col = tableColumn else { return nil }
            let commit = commits[row]
            let id = col.identifier

            let cell: NSTableCellView
            if let reused = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView {
                cell = reused
            } else {
                cell = NSTableCellView()
                cell.identifier = id
                let tf = NSTextField(labelWithString: "")
                tf.usesSingleLineMode = true
                tf.maximumNumberOfLines = 1
                tf.lineBreakMode = .byTruncatingTail
                tf.cell?.truncatesLastVisibleLine = true
                tf.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(tf)
                cell.textField = tf
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                    tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                    tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                ])
            }

            if let tf = cell.textField {
                switch id.rawValue {
                case "subject":
                    tf.stringValue = commit.subject
                    tf.font = XcodeTheme.logSubjectNSFont
                    tf.textColor = .labelColor
                    tf.alignment = .left
                    tf.toolTip = commit.hasBody ? "\(commit.subject)\n（点击查看完整多行提交信息）" : commit.subject
                case "author":
                    tf.stringValue = commit.author
                    tf.font = XcodeTheme.logMetaNSFont
                    tf.textColor = .secondaryLabelColor
                    tf.alignment = .left
                case "date":
                    tf.stringValue = commit.relativeDate
                    tf.font = XcodeTheme.logMetaNSFont
                    tf.textColor = .secondaryLabelColor
                    tf.alignment = .right
                case "hash":
                    tf.stringValue = commit.shortHash
                    tf.font = XcodeTheme.logHashNSFont
                    tf.textColor = .tertiaryLabelColor
                    tf.alignment = .right
                default:
                    break
                }
            }
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isProgrammaticSelection, let tableView else { return }
            let row = tableView.selectedRow
            guard row >= 0 && row < commits.count else { return }
            let hash = commits[row].hash
            guard hash != parent.selectedCommitID else { return }
            DispatchQueue.main.async { [weak self] in
                self?.parent.onSelectCommit(hash)
            }
        }
    }
}

private final class CommitLogRowView: NSTableRowView {
    var isUnpushed: Bool = false {
        didSet {
            if oldValue != isUnpushed {
                needsDisplay = true
            }
        }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        let isDark = XcodeTheme.isDarkAppearance(effectiveAppearance)
        let color = isUnpushed
            ? XcodeTheme.logUnpushedRowBackground(isDark: isDark)
            : XcodeTheme.logPushedRowBackground(isDark: isDark)
        color.setFill()
        dirtyRect.fill()
    }
}
