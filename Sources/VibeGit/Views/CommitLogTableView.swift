import SwiftUI
import AppKit

struct CommitLogTableView: NSViewRepresentable {
    let commits: [CommitEntry]
    let selectedCommitID: String?
    let selectionSyncToken: Int
    var onSelectCommit: (String) -> Void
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
        tableView.rowHeight = 24
        tableView.intercellSpacing = NSSize(width: 6, height: 0)
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.selectionHighlightStyle = .regular
        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator

        let subjectCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("subject"))
        subjectCol.resizingMask = .autoresizingMask
        tableView.addTableColumn(subjectCol)

        let authorCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("author"))
        authorCol.width = 90
        authorCol.minWidth = 65
        authorCol.maxWidth = 140
        tableView.addTableColumn(authorCol)

        let dateCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("date"))
        dateCol.width = 88
        dateCol.minWidth = 65
        dateCol.maxWidth = 120
        tableView.addTableColumn(dateCol)

        let hashCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("hash"))
        hashCol.width = 62
        hashCol.minWidth = 56
        hashCol.maxWidth = 76
        tableView.addTableColumn(hashCol)

        scrollView.documentView = tableView
        context.coordinator.tableView = tableView
        context.coordinator.scrollView = scrollView
        context.coordinator.installScrollObserver()
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        let needsReload = context.coordinator.commits != commits
        context.coordinator.commits = commits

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
    final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
        var parent: CommitLogTableView
        var commits: [CommitEntry] = []
        weak var tableView: NSTableView?
        weak var scrollView: NSScrollView?
        var isProgrammaticSelection = false
        nonisolated(unsafe) private var scrollObserver: NSObjectProtocol?

        init(_ parent: CommitLogTableView) {
            self.parent = parent
            self.commits = parent.commits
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
                tf.lineBreakMode = .byTruncatingTail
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
                    if commit.hasBody {
                        let attr = NSMutableAttributedString(
                            string: commit.subject + " ",
                            attributes: [
                                .font: NSFont.systemFont(ofSize: 12),
                                .foregroundColor: NSColor.labelColor
                            ]
                        )
                        attr.append(NSAttributedString(
                            string: "¶",
                            attributes: [
                                .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                                .foregroundColor: NSColor.controlAccentColor
                            ]
                        ))
                        tf.attributedStringValue = attr
                    } else {
                        tf.stringValue = commit.subject
                        tf.font = .systemFont(ofSize: 12)
                        tf.textColor = .labelColor
                    }
                    tf.alignment = .left
                case "author":
                    tf.stringValue = commit.author
                    tf.font = .systemFont(ofSize: 11)
                    tf.textColor = .secondaryLabelColor
                    tf.alignment = .left
                case "date":
                    tf.stringValue = commit.relativeDate
                    tf.font = .systemFont(ofSize: 11)
                    tf.textColor = .secondaryLabelColor
                    tf.alignment = .right
                case "hash":
                    tf.stringValue = commit.shortHash
                    tf.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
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
