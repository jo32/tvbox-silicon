import Foundation
import Testing
@testable import TVCore

struct AssistantMarkdownTests {
    @Test func pipeTableBecomesATable() {
        let text = """
        建议新建这几个分组：
        | 分组名 | 数量 | 内容 |
        |---|:---:|---:|
        | 秒播 | 18 | 韩剧 等 |
        | 体育 | 5 |

        要我直接建好吗？
        """
        let blocks = AssistantMarkdown.blocks(text)
        #expect(blocks.count == 3)
        #expect(blocks.first == .paragraph("建议新建这几个分组："))
        guard case .table(let table) = blocks[1] else { Issue.record("no table"); return }
        #expect(table.header == ["分组名", "数量", "内容"])
        #expect(table.alignments == [.leading, .center, .trailing])
        #expect(table.rows == [["秒播", "18", "韩剧 等"], ["体育", "5", ""]])
        #expect(blocks.last == .paragraph("要我直接建好吗？"))
    }

    @Test func unescapedPipesGoBackIntoTheLastColumn() {
        let text = "| 分组名 | 数量 | 内容 |\n|---|---|---|\n| 4K 云盘 | 15 | 玩偶|4K、多多|4K |"
        guard case .table(let table) = AssistantMarkdown.blocks(text).first else { Issue.record("no table"); return }
        #expect(table.rows == [["4K 云盘", "15", "玩偶|4K、多多|4K"]])
    }

    @Test func escapedPipeStaysInItsCell() {
        let text = "| 名称 | 数量 |\n| --- | --- |\n| 玩偶\\|4K | 3 |"
        guard case .table(let table) = AssistantMarkdown.blocks(text).first else { Issue.record("no table"); return }
        #expect(table.rows == [["玩偶|4K", "3"]])
    }

    @Test func tableWithoutOuterPipes() {
        let text = "Name | Count\n--- | ---\nA | 1"
        guard case .table(let table) = AssistantMarkdown.blocks(text).first else { Issue.record("no table"); return }
        #expect(table.header == ["Name", "Count"])
        // Without a leading pipe a row doesn't continue the table.
        #expect(table.rows.isEmpty)
    }

    @Test func notATable() {
        #expect(AssistantMarkdown.blocks("A | B\nmore words") == [.paragraph("A | B\nmore words")])
        #expect(AssistantMarkdown.blocks("#1 pick") == [.paragraph("#1 pick")])
    }

    @Test func streamingTableShowsItsHeaderEarly() {
        let blocks = AssistantMarkdown.blocks("| A | B |\n|---|---|\n| 1 |")
        guard case .table(let table) = blocks.first else { Issue.record("no table"); return }
        #expect(table.rows == [["1", ""]])
    }

    @Test func textAfterTableEndsIt() {
        let blocks = AssistantMarkdown.blocks("| A |\n|---|\n| 1 |\nAfter")
        #expect(blocks.count == 2)
        #expect(blocks.last == .paragraph("After"))
    }

    @Test func headings() {
        #expect(AssistantMarkdown.blocks("# One\n### Three\n####### seven") ==
                [.heading(level: 1, "One"), .heading(level: 3, "Three"), .paragraph("####### seven")])
        #expect(AssistantMarkdown.blocks("Title\n===\nSub\n---") == [.heading(level: 1, "Title"), .heading(level: 2, "Sub")])
    }

    @Test func nestedNumberedAndTaskLists() {
        let text = "- one\n  - inner\n    1) deep\n  - inner two\n- [x] done\n- [ ] todo\n2. second\n   more words"
        #expect(AssistantMarkdown.blocks(text) == [
            .bullet(marker: "•", "one", depth: 0),
            .bullet(marker: "◦", "inner", depth: 1),
            .bullet(marker: "1)", "deep", depth: 2),
            .bullet(marker: "◦", "inner two", depth: 1),
            .task(done: true, "done", depth: 0),
            .task(done: false, "todo", depth: 0),
            .bullet(marker: "2.", "second\nmore words", depth: 0),
        ])
        #expect(AssistantMarkdown.blocks("+ plus\n**bold** words") == [.bullet(marker: "•", "plus", depth: 0), .paragraph("**bold** words")])
    }

    @Test func quotesRulesAndCode() {
        let text = "> quoted\n> - item\n\n---\n* * *\n```swift\nlet a = 1\n```\n~~~\nplain\n~~~"
        #expect(AssistantMarkdown.blocks(text) == [
            .quote([.paragraph("quoted"), .bullet(marker: "•", "item", depth: 0)]),
            .rule, .rule,
            .code(language: "swift", "let a = 1"),
            .code(language: nil, "plain"),
        ])
        // A fence still open while the answer streams.
        #expect(AssistantMarkdown.blocks("```\nhalf") == [.code(language: nil, "half")])
    }

    @Test func lineBreakInCell() {
        guard case .table(let table) = AssistantMarkdown.blocks("| A |\n|---|\n| 1<br>2 |").first else { Issue.record("no table"); return }
        #expect(table.rows == [["1\n2"]])
    }
}
