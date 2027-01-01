// MarkdownModule.swift — macotron.markdown: Markdown to HTML a panel can show
import CQuickJS
import Foundation
import MacotronEngine

@MainActor
public final class MarkdownModule: NativeModule {
    public let name = "markdown"

    public init() {}

    public func register(in engine: Engine, options: [String: Any]) {
        let ctx = engine.context!
        let global = JS_GetGlobalObject(ctx)
        let macotron = JSBridge.getProperty(ctx, global, "macotron")
        let markdown = JS_NewObject(ctx)

        JSBridge.fn(ctx, markdown, "html", 1) { ctx, _, argc, argv in
            guard let ctx, let argv, argc >= 1 else { return QJS_Undefined() }
            return JSBridge.newString(ctx, MarkdownHTML.render(JSBridge.toString(ctx, argv[0]) ?? ""))
        }

        JS_SetPropertyStr(ctx, macotron, "markdown", markdown)
        JS_FreeValue(ctx, macotron)
        JS_FreeValue(ctx, global)
    }
}

/// Markdown to HTML through Foundation's own parser (CommonMark plus tables and
/// strikethrough).
///
/// The text is often a model's, so nothing in it may become markup: every
/// character is escaped, raw HTML shows as the text it is, images become links
/// rather than requests, and a link keeps its address only when it is http,
/// https or mailto.
enum MarkdownHTML {
    static func render(_ source: String) -> String {
        guard let text = try? AttributedString(
            markdown: source,
            options: .init(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        ) else { return "<p>\(escape(source))</p>" }

        var html = ""
        var open: [PresentationIntent.IntentType] = []
        // Cells in the current row so far: the parser leaves empty ones out.
        var cells = 0

        func close(to depth: Int) {
            while open.count > depth {
                let block = open.removeLast()
                if case .tableHeaderRow = block.kind { html += emptyCells(upTo: columns(open), from: cells, "th") }
                if case .tableRow = block.kind { html += emptyCells(upTo: columns(open), from: cells, "td") }
                html += isHeader(open) && isCell(block) ? "</th>" : tags(block.kind).close
            }
        }

        for run in text.runs {
            // Innermost first, from the parser; the page needs outermost first.
            let path = Array((run.presentationIntent?.components ?? []).reversed())
            var shared = 0
            while shared < open.count, shared < path.count, open[shared] == path[shared] { shared += 1 }
            close(to: shared)
            for block in path[shared...] {
                switch block.kind {
                case .tableHeaderRow, .tableRow:
                    cells = 0
                case .tableCell(let column):
                    html += emptyCells(upTo: column, from: cells, isHeader(open) ? "th" : "td")
                    cells = column + 1
                default:
                    break
                }
                open.append(block)
                html += isHeader(open.dropLast()) && isCell(block) ? "<th>" : tags(block.kind).open
            }
            html += inline(String(text[run.range].characters), run)
        }
        close(to: 0)
        return html
    }

    private static func isCell(_ block: PresentationIntent.IntentType) -> Bool {
        if case .tableCell = block.kind { return true }
        return false
    }

    private static func isHeader(_ blocks: some BidirectionalCollection<PresentationIntent.IntentType>) -> Bool {
        if case .tableHeaderRow? = blocks.last?.kind { return true }
        return false
    }

    private static func columns(_ open: [PresentationIntent.IntentType]) -> Int {
        for block in open.reversed() {
            if case .table(let columns) = block.kind { return columns.count }
        }
        return 0
    }

    private static func emptyCells(upTo column: Int, from: Int, _ tag: String) -> String {
        String(repeating: "<\(tag)></\(tag)>", count: max(0, column - from))
    }

    private static func tags(_ kind: PresentationIntent.Kind) -> (open: String, close: String) {
        switch kind {
        case .paragraph: return ("<p>", "</p>")
        case .header(let level): return ("<h\(level)>", "</h\(level)>")
        case .orderedList: return ("<ol>", "</ol>")
        case .unorderedList: return ("<ul>", "</ul>")
        // `value` keeps a list that starts at 3, or resumes after a code block, honest.
        case .listItem(let ordinal): return ("<li value=\"\(ordinal)\">", "</li>")
        case .codeBlock: return ("<pre><code>", "</code></pre>")
        case .blockQuote: return ("<blockquote>", "</blockquote>")
        case .thematicBreak: return ("<hr>", "")
        case .table: return ("<table>", "</table>")
        case .tableHeaderRow, .tableRow: return ("<tr>", "</tr>")
        case .tableCell: return ("<td>", "</td>")
        @unknown default: return ("", "")
        }
    }

    private static func inline(_ text: String, _ run: AttributedString.Runs.Run) -> String {
        let blocks = run.presentationIntent?.components ?? []
        // The parser stands a character in for the rule itself.
        if blocks.contains(where: { $0.kind == .thematicBreak }) { return "" }
        let style = run.inlinePresentationIntent ?? []
        if style.contains(.lineBreak) { return "<br>" }
        if style.contains(.softBreak) { return "\n" }

        var html = escape(text)
        if style.contains(.code) { html = "<code>\(html)</code>" }
        if style.contains(.strikethrough) { html = "<s>\(html)</s>" }
        if style.contains(.emphasized) { html = "<em>\(html)</em>" }
        if style.contains(.stronglyEmphasized) { html = "<strong>\(html)</strong>" }
        if let url = run.link ?? run.imageURL,
           ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            html = "<a href=\"\(escape(url.absoluteString))\">\(html)</a>"
        }
        return html
    }

    private static func escape(_ text: String) -> String {
        text.replacing("&", with: "&amp;")
            .replacing("<", with: "&lt;")
            .replacing(">", with: "&gt;")
            .replacing("\"", with: "&quot;")
    }
}
