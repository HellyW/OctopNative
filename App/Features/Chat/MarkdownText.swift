import SwiftUI
import UIKit

/// Block-level Markdown rendering with no third-party dependency.
/// A small line parser splits headings, lists, quotes, tables,
/// rules and fenced code; inline emphasis/links/code inside a block
/// go through `AttributedString(markdown:)`. Incomplete streamed
/// Markdown degrades to plain paragraph text instead of jumping:
/// an unclosed fence renders as a code card, a partial table row
/// stays a paragraph until its separator line arrives.
struct MarkdownText: View {
    var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacingM) {
            ForEach(Array(Self.blocks(of: text).enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    enum Block: Equatable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case list(items: [String], ordered: Bool)
        case quote(String)
        case table(header: [String], rows: [[String]])
        case code(language: String?, code: String)
        case rule
    }

    @ViewBuilder
    private func blockView(_ block: Block) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(Self.attributed(text))
                .font(Self.headingFont(level: level))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, level <= 2 ? Theme.spacingS : 0)
        case .paragraph(let text):
            Text(Self.attributed(text))
                .font(.body)
                .lineSpacing(Theme.readingLineSpacing)
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .list(let items, let ordered):
            VStack(alignment: .leading, spacing: Theme.spacingXS) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: Theme.spacingS) {
                        Text(ordered ? "\(index + 1)." : "•")
                            .foregroundStyle(Theme.textSecondary)
                            .frame(minWidth: 18, alignment: .trailing)
                        Text(Self.attributed(item))
                            .font(.body)
                            .lineSpacing(Theme.readingLineSpacing)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        case .quote(let text):
            HStack(spacing: Theme.spacingS) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Theme.borderStrong)
                    .frame(width: 3)
                Text(Self.attributed(text))
                    .font(.body)
                    .lineSpacing(Theme.readingLineSpacing)
                    .foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .table(let header, let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    tableRow(header, isHeader: true)
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        Divider()
                        tableRow(row, isHeader: false)
                    }
                }
                .padding(.vertical, Theme.spacingXS)
            }
            .themeCard(radius: Theme.radiusCard)
        case .code(let language, let code):
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Theme.spacingS) {
                    Text(language ?? "代码")
                        .font(.caption2)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Button {
                        Haptics.selection()
                        UIPasteboard.general.string = code
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                            .font(.caption2)
                            .frame(minHeight: Theme.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityLabel("复制代码")
                }
                .padding(.horizontal, Theme.spacingM)
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code)
                        .font(.system(.footnote, design: .monospaced))
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .padding(.horizontal, Theme.spacingM)
                        .padding(.bottom, Theme.spacingM)
                }
            }
            .themeCard(radius: Theme.radiusCard)
        case .rule:
            Divider()
                .padding(.vertical, Theme.spacingXS)
        }
    }

    private func tableRow(_ cells: [String], isHeader: Bool) -> some View {
        HStack(alignment: .top, spacing: Theme.spacingM) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                Text(Self.attributed(cell))
                    .font(isHeader ? .footnote.bold() : .footnote)
                    .textSelection(.enabled)
                    .frame(minWidth: 64, alignment: .leading)
            }
        }
        .padding(.horizontal, Theme.spacingM)
        .padding(.vertical, Theme.spacingXS)
    }

    private static func headingFont(level: Int) -> Font {
        switch level {
        case 1: return .title3.bold()
        case 2: return .headline
        case 3: return .subheadline.bold()
        default: return .footnote.bold()
        }
    }

    // MARK: - Parsing (pure, unit-tested)

    nonisolated static func blocks(of text: String) -> [Block] {
        var result: [Block] = []
        var paragraph: [String] = []
        var listItems: [String] = []
        var listOrdered = false
        var quoteLines: [String] = []
        var codeLines: [String] = []
        var codeLanguage: String?
        var inCode = false

        func flushParagraph() {
            let joined = paragraph.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            paragraph = []
            if !joined.isEmpty {
                result.append(.paragraph(joined))
            }
        }
        func flushList() {
            if !listItems.isEmpty {
                result.append(.list(items: listItems, ordered: listOrdered))
                listItems = []
            }
        }
        func flushQuote() {
            let joined = quoteLines.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            quoteLines = []
            if !joined.isEmpty {
                result.append(.quote(joined))
            }
        }
        func flushAll() {
            flushParagraph()
            flushList()
            flushQuote()
        }

        let lines = text.components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if inCode {
                if trimmed.hasPrefix("```") {
                    result.append(.code(
                        language: codeLanguage,
                        code: codeLines.joined(separator: "\n")
                    ))
                    codeLines = []
                    codeLanguage = nil
                    inCode = false
                } else {
                    codeLines.append(line)
                }
                index += 1
                continue
            }

            if trimmed.hasPrefix("```") {
                flushAll()
                let language = String(trimmed.dropFirst(3))
                    .trimmingCharacters(in: .whitespaces)
                codeLanguage = language.isEmpty ? nil : language
                inCode = true
                index += 1
                continue
            }

            if trimmed.isEmpty {
                flushAll()
                index += 1
                continue
            }

            // Table: header row followed by a --- separator row.
            if trimmed.contains("|"), index + 1 < lines.count,
               isTableSeparator(lines[index + 1]) {
                flushAll()
                let header = tableCells(trimmed)
                var rows: [[String]] = []
                index += 2
                while index < lines.count {
                    let rowLine = lines[index]
                        .trimmingCharacters(in: .whitespaces)
                    guard rowLine.contains("|"), !rowLine.isEmpty else { break }
                    rows.append(tableCells(rowLine))
                    index += 1
                }
                result.append(.table(header: header, rows: rows))
                continue
            }

            if let heading = headingParts(trimmed) {
                flushAll()
                result.append(.heading(level: heading.level, text: heading.text))
                index += 1
                continue
            }

            if isRule(trimmed) {
                flushAll()
                result.append(.rule)
                index += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                flushList()
                quoteLines.append(
                    String(trimmed.dropFirst())
                        .trimmingCharacters(in: .whitespaces)
                )
                index += 1
                continue
            }

            if let item = listItem(trimmed) {
                flushParagraph()
                flushQuote()
                if !listItems.isEmpty && listOrdered != item.ordered {
                    flushList()
                }
                listOrdered = item.ordered
                listItems.append(item.text)
                index += 1
                continue
            }

            flushList()
            flushQuote()
            paragraph.append(line)
            index += 1
        }

        if inCode {
            // Unclosed fence while streaming: show what arrived.
            result.append(.code(
                language: codeLanguage,
                code: codeLines.joined(separator: "\n")
            ))
        }
        flushAll()
        if result.isEmpty {
            result = [.paragraph(text)]
        }
        return result
    }

    nonisolated private static func headingParts(
        _ line: String
    ) -> (level: Int, text: String)? {
        var level = 0
        for character in line {
            if character == "#" {
                level += 1
            } else {
                break
            }
        }
        guard (1...6).contains(level) else { return nil }
        let rest = line.dropFirst(level)
        guard rest.hasPrefix(" ") else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (level, text)
    }

    nonisolated private static func isRule(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3 else { return false }
        return compact.allSatisfy { $0 == "-" }
            || compact.allSatisfy { $0 == "*" }
            || compact.allSatisfy { $0 == "_" }
    }

    nonisolated private static func listItem(
        _ line: String
    ) -> (text: String, ordered: Bool)? {
        for marker in ["- ", "* ", "+ "] where line.hasPrefix(marker) {
            let text = String(line.dropFirst(marker.count))
                .trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : (text, false)
        }
        // Ordered: digits, then ". " or ") ".
        var digits = ""
        for character in line {
            if character.isNumber {
                digits.append(character)
            } else {
                break
            }
        }
        if !digits.isEmpty, digits.count <= 3 {
            let rest = line.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
                let text = String(rest.dropFirst(2))
                    .trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : (text, true)
            }
        }
        return nil
    }

    nonisolated private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-") else { return false }
        let allowed: Set<Character> = ["|", "-", ":", " "]
        return trimmed.allSatisfy { allowed.contains($0) }
    }

    nonisolated private static func tableCells(_ line: String) -> [String] {
        var text = line
        if text.hasPrefix("|") { text = String(text.dropFirst()) }
        if text.hasSuffix("|") { text = String(text.dropLast()) }
        return text.components(separatedBy: "|").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
    }

    /// Legacy segment API kept for existing tests/callers.
    enum Segment: Equatable {
        case markdown(String)
        case code(String)
    }

    nonisolated static func segments(of text: String) -> [Segment] {
        blocks(of: text).map { block in
            if case .code(_, let code) = block {
                return .code(code)
            }
            return .markdown(Self.plainText(of: block))
        }
    }

    nonisolated private static func plainText(of block: Block) -> String {
        switch block {
        case .heading(_, let text): return text
        case .paragraph(let text): return text
        case .list(let items, _): return items.joined(separator: "\n")
        case .quote(let text): return text
        case .table(let header, let rows):
            return ([header] + rows).map { $0.joined(separator: " | ") }
                .joined(separator: "\n")
        case .code(_, let code): return code
        case .rule: return ""
        }
    }

    /// 全部内联 Markdown 的唯一漏斗：命中 MarkdownParseCache 免重复解析。
    nonisolated static func attributed(_ markdown: String) -> AttributedString {
        MarkdownParseCache.attributed(
            markdown, parse: MarkdownText.attributedUncached)
    }

    /// 未缓存实现（缓存未命中时的 parse 回调）。
    nonisolated private static func attributedUncached(
        _ markdown: String
    ) -> AttributedString {
        if let parsed = try? AttributedString(
            markdown: markdown,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            return parsed
        }
        return AttributedString(markdown)
    }
}

// MARK: - Parse cache (2026-12-31)

/// `attributed(_:)` 的解析结果缓存：键 = 内联源文本（NSString 等值比较，
/// 无哈希碰撞），值 = AttributedString。块级缓存同时覆盖两条热路径——
/// 千条消息滚动（LazyVStack 重建气泡时免重复解析）与流式（已完成的
/// 段落/列表项/表格单元格在各 flush 间稳定命中，只有增长中的尾段重析）。
/// 颜色与字体不烘进缓存值（由视图修饰符施加），跨浅深色复用安全。
enum MarkdownParseCache {
    /// 输入低于该字节量不缓存：流式中增长尾段每次 flush 都是新文本，
    /// 短输入解析本就便宜，不缓存可避免缓存被流式碎屑灌满。
    static let minCachedBytes = 64

    /// 条目与成本上限（≈千条消息 × 每条数个内联块的量级）；
    /// NSCache 另会在系统内存压力下自动淘汰。
    private static let countLimit = 4096
    private static let totalCostLimitBytes = 4 * 1024 * 1024

    private final class Box {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimitBytes
        return cache
    }()

    private static let lock = NSLock()
    private static var hitCount = 0
    private static var missCount = 0

    static func attributed(
        _ markdown: String, parse: (String) -> AttributedString
    ) -> AttributedString {
        if markdown.utf8.count < minCachedBytes {
            return parse(markdown)
        }
        let key = markdown as NSString
        if let boxed = cache.object(forKey: key) {
            lock.lock()
            hitCount += 1
            lock.unlock()
            return boxed.value
        }
        lock.lock()
        missCount += 1
        lock.unlock()
        let parsed = parse(markdown)
        cache.setObject(Box(parsed), forKey: key, cost: markdown.utf8.count)
        return parsed
    }

    static func removeAll() { cache.removeAllObjects() }

    static func resetStatistics() {
        lock.lock()
        hitCount = 0
        missCount = 0
        lock.unlock()
    }

    /// 命中/未命中计数（基准与测试用）。
    static var statistics: (hits: Int, misses: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (hitCount, missCount)
    }
}
