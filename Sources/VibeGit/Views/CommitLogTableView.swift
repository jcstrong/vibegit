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
        scrollView.drawsBackground = false

        let tableView = NSTableView()
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.rowHeight = 46
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.selectionHighlightStyle = .regular
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator
        tableView.target = context.coordinator
        tableView.action = #selector(Coordinator.handleRowClick(_:))

        let entryCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("commitEntry"))
        entryCol.minWidth = 100
        entryCol.width = 240
        entryCol.resizingMask = .autoresizingMask
        tableView.addTableColumn(entryCol)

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
        tableView.sizeLastColumnToFit()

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
            guard row >= 0 && row < commits.count else { return nil }
            let commit = commits[row]
            let id = NSUserInterfaceItemIdentifier("commitEntryCell")

            let cell: CommitEntryCellView
            if let reused = tableView.makeView(withIdentifier: id, owner: nil) as? CommitEntryCellView {
                cell = reused
            } else {
                cell = CommitEntryCellView()
                cell.identifier = id
            }
            cell.configure(with: commit)
            return cell
        }

        @objc func handleRowClick(_ sender: NSTableView) {
            let row = sender.clickedRow
            guard row >= 0 && row < commits.count else { return }
            let hash = commits[row].hash
            DispatchQueue.main.async { [weak self] in
                self?.parent.onSelectCommit(hash)
            }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isProgrammaticSelection, let tableView else { return }
            let row = tableView.selectedRow
            guard row >= 0 && row < commits.count else { return }
            // Skip if this selection change was triggered by a mouse click (handled by handleRowClick)
            if tableView.clickedRow == row { return }
            let hash = commits[row].hash
            guard hash != parent.selectedCommitID else { return }
            DispatchQueue.main.async { [weak self] in
                self?.parent.onSelectCommit(hash)
            }
        }
    }
}

private final class CommitEntryCellView: NSTableCellView {
    private let subjectLabel = NSTextField(labelWithString: "")
    private let hashLabel = NSTextField(labelWithString: "")
    private let authorLabel = NSTextField(labelWithString: "")
    private let dateLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        for tf in [subjectLabel, hashLabel, authorLabel, dateLabel] {
            tf.usesSingleLineMode = true
            tf.maximumNumberOfLines = 1
            tf.lineBreakMode = .byTruncatingTail
            tf.cell?.truncatesLastVisibleLine = true
            tf.translatesAutoresizingMaskIntoConstraints = false
            addSubview(tf)
        }

        subjectLabel.font = XcodeTheme.logSubjectNSFont
        subjectLabel.textColor = .labelColor

        hashLabel.font = XcodeTheme.logHashNSFont
        hashLabel.textColor = .tertiaryLabelColor
        hashLabel.setContentHuggingPriority(.required, for: .horizontal)
        hashLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        authorLabel.font = XcodeTheme.logMetaNSFont
        authorLabel.textColor = .secondaryLabelColor
        authorLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        dateLabel.font = XcodeTheme.logMetaNSFont
        dateLabel.textColor = .secondaryLabelColor
        dateLabel.alignment = .right
        dateLabel.setContentHuggingPriority(.required, for: .horizontal)
        dateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        NSLayoutConstraint.activate([
            subjectLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            subjectLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            subjectLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            hashLabel.topAnchor.constraint(equalTo: subjectLabel.bottomAnchor, constant: 3),
            hashLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),

            authorLabel.centerYAnchor.constraint(equalTo: hashLabel.centerYAnchor),
            authorLabel.leadingAnchor.constraint(equalTo: hashLabel.trailingAnchor, constant: 6),
            authorLabel.trailingAnchor.constraint(lessThanOrEqualTo: dateLabel.leadingAnchor, constant: -8),

            dateLabel.centerYAnchor.constraint(equalTo: hashLabel.centerYAnchor),
            dateLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        ])
    }

    func configure(with commit: CommitEntry) {
        subjectLabel.stringValue = commit.subject
        subjectLabel.toolTip = commit.hasBody ? "\(commit.subject)\n（点击查看完整多行提交信息）" : commit.subject
        hashLabel.stringValue = commit.shortHash
        authorLabel.stringValue = commit.author
        dateLabel.stringValue = commit.relativeDate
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

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        .normal
    }

    override func drawBackground(in dirtyRect: NSRect) {
        let isDark = XcodeTheme.isDarkAppearance(effectiveAppearance)
        let cardRect = bounds.insetBy(dx: 6, dy: 2)

        if isUnpushed {
            let bg = XcodeTheme.logUnpushedRowBackground(isDark: isDark)
            bg.setFill()
            NSBezierPath(roundedRect: cardRect, xRadius: 6, yRadius: 6).fill()
        }

        // Subtle left status indicator bar (amber for unpushed, muted green for pushed)
        let barColor = isUnpushed
            ? XcodeTheme.logUnpushedIndicatorColor(isDark: isDark)
            : XcodeTheme.logPushedIndicatorColor(isDark: isDark)
        let barRect = NSRect(x: 8, y: bounds.midY - 9, width: 2.5, height: 18)
        barColor.setFill()
        NSBezierPath(roundedRect: barRect, xRadius: 1.25, yRadius: 1.25).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let isDark = XcodeTheme.isDarkAppearance(effectiveAppearance)
        let selectionRect = bounds.insetBy(dx: 6, dy: 2)
        let path = NSBezierPath(roundedRect: selectionRect, xRadius: 6, yRadius: 6)

        XcodeTheme.selectionFillNSColor(isDark: isDark).setFill()
        path.fill()

        XcodeTheme.selectionBorderNSColor(isDark: isDark).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}
