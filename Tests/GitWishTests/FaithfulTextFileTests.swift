import Foundation
import Darwin
import Testing
@testable import GitWish
@testable import GitWishCore

@Suite("FaithfulTextFile Byte-Fidelity & POSIX Safe Write Tests")
struct FaithfulTextFileTests {
    @Test("Round-trips BOM, CRLF, LF, CR, mixed EOLs, tabs, and missing trailing newline byte-for-byte")
    func byteForByteRoundTrip() {
        let samples: [Data] = [
            Data(),
            Data([0xEF, 0xBB, 0xBF]),
            Data("hello\nworld\n".utf8),
            Data("hello\r\nworld\r\n".utf8),
            Data("hello\r\nworld".utf8),
            Data([0xEF, 0xBB, 0xBF]) + Data("# Title\r\n\r\n\tmake build\r\nline4".utf8),
            Data("lf\ncrlf\r\ncr\rtail".utf8),
            Data("\n".utf8),
            Data("\r\n".utf8)
        ]

        for sample in samples {
            let parsed = FaithfulTextFile.parseUTF8(data: sample)
            #expect(parsed != nil)
            if let parsed {
                #expect(parsed.serialize() == sample)
                // Reconciling untouched normalizedText must also remain byte-identical
                let reconciled = parsed.applyingNormalizedText(parsed.normalizedText)
                #expect(reconciled.serialize() == sample)
            }
        }
    }

    @Test("Single-character edit produces exact single-line diff across 1000 randomized fuzz runs")
    func fuzzSingleCharacterEditsProduceMinimalDiff() {
        let baseSamples: [Data] = [
            Data([0xEF, 0xBB, 0xBF]) + Data("# README\r\n\r\nParagraph one.\r\n\r\n```makefile\r\nbuild:\r\n\tgo build ./...\r\n```\r\nLast line no eol".utf8),
            Data("# Mixed\nLine 2 CRLF\r\nLine 3 CR\rLine 4 LF\nLine 5 CRLF\r\n".utf8),
            Data("- [ ] 任务一\r\n- [x] 任务二\r\n- [ ] 任务三\r\n".utf8)
        ]

        var rng = SplitMix64(seed: 0x56494245_47495401)

        for iteration in 0..<1000 {
            let sample = baseSamples[iteration % baseSamples.count]
            guard let original = FaithfulTextFile.parseUTF8(data: sample) else {
                Issue.record("Failed to parse sample \(iteration)")
                return
            }

            let lineIdx = Int(rng.next() % UInt64(original.lines.count))
            let lineNumber = lineIdx + 1
            let oldText = original.lines[lineIdx].text
            let modifiedLine = oldText + "X"

            let patched = original.applyingBlockPatch(
                startLine: lineNumber,
                endLine: lineNumber,
                newLines: [modifiedLine]
            )

            #expect(patched.hasUTF8BOM == original.hasUTF8BOM)
            #expect(patched.lines.count == original.lines.count)
            for idx in 0..<original.lines.count {
                #expect(patched.lines[idx].eol == original.lines[idx].eol)
                if idx == lineIdx {
                    #expect(patched.lines[idx].text == modifiedLine)
                } else {
                    #expect(patched.lines[idx].text == original.lines[idx].text)
                }
            }

            // Full-text path must yield identical bytes to block-patch path
            let viaFullText = original.applyingNormalizedText(patched.normalizedText)
            #expect(viaFullText.serialize() == patched.serialize())
        }
    }

    @Test("Toggles GFM task list checkboxes while preserving indentation, markers, and CRLF")
    func togglesTaskCheckboxesPreservingFormat() {
        let raw = Data("- [ ] 第一项\r\n  * [x] 嵌套项\r\n> 1. [ ] 引用任务\r\n普通文本 [ ] 非任务\r\n".utf8)
        let file = FaithfulTextFile.parseUTF8(data: raw)!

        let t1 = file.togglingTaskCheckbox(atLine: 1)!
        #expect(t1.lines[0].text == "- [x] 第一项")
        #expect(t1.lines[0].eol == .crlf)

        let t2 = t1.togglingTaskCheckbox(atLine: 2)!
        #expect(t2.lines[1].text == "  * [ ] 嵌套项")
        #expect(t2.lines[1].eol == .crlf)

        let t3 = t2.togglingTaskCheckbox(atLine: 3)!
        #expect(t3.lines[2].text == "> 1. [x] 引用任务")

        #expect(t3.togglingTaskCheckbox(atLine: 4) == nil)
    }

    @Test("POSIX safe write preserves symlinks, executable permissions (0755), hard links, and CAS conflict detection")
    func posixSafeWritePreservesSymlinkPermissionsHardLinksAndCAS() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-faithful-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. Symlink + 0755 executable permissions
        let realFile = tmpDir.appendingPathComponent("real-readme.md")
        let symlinkFile = tmpDir.appendingPathComponent("README.md")
        let initialData = Data("# Hello\r\nWorld\r\n".utf8)
        try initialData.write(to: realFile)
        #expect(chmod(realFile.path, 0o755) == 0)
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: realFile)

        let parsed = FaithfulTextFile.parseUTF8(data: try Data(contentsOf: symlinkFile))!
        let edited = parsed.applyingBlockPatch(startLine: 2, endLine: 2, newLines: ["GitWish"])
        let written = try edited.writeSafely(to: symlinkFile, checkCAS: true)

        // Symlink must still be a symlink!
        var lst = stat()
        #expect(lstat(symlinkFile.path, &lst) == 0)
        #expect((lst.st_mode & S_IFMT) == S_IFLNK)

        // Real target must keep 0755 permissions and exact CRLF bytes!
        var st = stat()
        #expect(stat(realFile.path, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o755)
        #expect(try Data(contentsOf: realFile) == Data("# Hello\r\nGitWish\r\n".utf8))

        // 2. CAS conflict detection when external process modifies disk
        try Data("# External Agent Edit\r\n".utf8).write(to: realFile)
        #expect(throws: FaithfulWriteError.self) {
            _ = try written.writeSafely(to: symlinkFile, checkCAS: true)
        }

        // 3. Hard link preservation (`st_nlink == 2` remains same inode)
        let hardA = tmpDir.appendingPathComponent("hardA.md")
        let hardB = tmpDir.appendingPathComponent("hardB.md")
        try Data("orig\n".utf8).write(to: hardA)
        #expect(link(hardA.path, hardB.path) == 0)

        var stBefore = stat()
        #expect(stat(hardA.path, &stBefore) == 0)
        #expect(stBefore.st_nlink == 2)

        _ = try FaithfulTextFile.writeDataSafely(Data("updated\n".utf8), to: hardA)

        var stAfterA = stat()
        var stAfterB = stat()
        #expect(stat(hardA.path, &stAfterA) == 0)
        #expect(stat(hardB.path, &stAfterB) == 0)
        #expect(stAfterA.st_ino == stBefore.st_ino)
        #expect(stAfterA.st_ino == stAfterB.st_ino)
        #expect(stAfterA.st_nlink == 2)
        #expect(try Data(contentsOf: hardB) == Data("updated\n".utf8))
    }

    @Test("deletingBlockRange swallows one adjacent blank separator line and preserves BOM/EOLs")
    func deletingBlockRangeSwallowsSingleSeparatorBlankLine() {
        // Middle block surrounded by blank lines -> swallows trailing blank line (no double blank line)
        let midRaw = Data([0xEF, 0xBB, 0xBF]) + Data("# Title\r\n\r\nMiddle block.\r\n\r\nFooter.\r\n".utf8)
        let midFile = FaithfulTextFile.parseUTF8(data: midRaw)!
        let afterMidDelete = midFile.deletingBlockRange(startLine: 3, endLine: 3)
        #expect(afterMidDelete.hasUTF8BOM == true)
        #expect(afterMidDelete.serialize() == Data([0xEF, 0xBB, 0xBF]) + Data("# Title\r\n\r\nFooter.\r\n".utf8))

        // First block -> swallows trailing blank line
        let afterFirstDelete = midFile.deletingBlockRange(startLine: 1, endLine: 1)
        #expect(afterFirstDelete.serialize() == Data([0xEF, 0xBB, 0xBF]) + Data("Middle block.\r\n\r\nFooter.\r\n".utf8))

        // Last block -> swallows preceding blank line
        let afterLastDelete = midFile.deletingBlockRange(startLine: 5, endLine: 5)
        #expect(afterLastDelete.serialize() == Data([0xEF, 0xBB, 0xBF]) + Data("# Title\r\n\r\nMiddle block.\r\n".utf8))

        // Multi-block range deletion preserving untouched CRLF/LF lines
        let multiRaw = Data("A\n\nB\r\n\r\nC\r\n\r\nD\n".utf8)
        let multiFile = FaithfulTextFile.parseUTF8(data: multiRaw)!
        let afterMultiDelete = multiFile.deletingBlockRange(startLine: 3, endLine: 5)
        #expect(afterMultiDelete.serialize() == Data("A\n\nD\n".utf8))
    }
}

private struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
