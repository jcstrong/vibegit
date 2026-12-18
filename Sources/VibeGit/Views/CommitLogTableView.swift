import SwiftUI
import AppKit

struct CommitLogTableView: NSViewRepresentable {
    let commits: [CommitEntry]
    @Binding var selectedCommitID: String?
    var onSelectCommit: (String) -> Void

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
        authorCol.width = 95
        authorCol.minWidth = 70
        authorCol.maxWidth = 140
        tableView.addTableColumn(authorCol)

        let dateCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("date"))
        dateCol.width = 95
        dateCol.minWidth = 70
        dateCol.maxWidth = 130
        tableView.addTableColumn(dateCol)

        let hashCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("hash"))
        hashCol.width = 66
        hashCol.minWidth = 60
        hashCol.maxWidth = 80
        tableView.addTableColumn(hashCol)

        scrollView.documentView = tableView
        context.coordinator.tableView = tableView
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

    final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
        var parent: CommitLogTableView
        var commits: [CommitEntry] = []
        weak var tableView: NSTableView?
        var isProgrammaticSelection = false

        init(_ parent: CommitLogTableView) {
            self.parent = parent
            self.commits = parent.commits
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
                    tf.stringValue = commit.subject
                    tf.font = .systemFont(ofSize: 12)
                    tf.textColor = .labelColor
                case "author":
                    tf.stringValue = commit.author
                    tf.font = .systemFont(ofSize: 11)
                    tf.textColor = .secondaryLabelColor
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
            DispatchQueue.main.async { [weak self] in
                self?.parent.selectedCommitID = hash
                self?.parent.onSelectCommit(hash)
            }
        }
    }
}
