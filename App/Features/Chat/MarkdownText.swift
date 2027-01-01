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

    @State private var toast: ToastMessage?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacingL) {
            ForEach(Array(Self.blocks(of: text).enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .toast($toast)
    }

    struct ListItem: Equatable {
        var text: String
        var level: Int = 0
        var checked: Bool?
    }

    enum TableAlignment: Equatable {
        case leading
        case center
        case trailing
    }

    enum Block: Equatable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case list(items: [ListItem], ordered: Bool)
        case quote(String)
        case table(
            header: [String], rows: [[String]],
            alignments: [TableAlignment])
        case code(language: String?, code: String)
        case image(alt: String, url: String)
        case rule
    }

    @ViewBuilder
    private func blockView(_ block: Block) -> some View {
        switch block {
        case .heading(let level, let text):
            VStack(alignment: .leading, spacing: Theme.spacingS) {
                Text(Self.attributed(text))
                    .font(Typography.markdownHeading(level: level))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if level <= 2 {
                    Rectangle()
                        .fill(Theme.borderSubtle)
                        .frame(height: 1)
                }
            }
            .padding(.top, level == 1 ? Theme.spacingS : 0)
        case .paragraph(let text):
            Text(Self.attributed(text))
                .font(Typography.body)
                .lineSpacing(Theme.readingLineSpacing)
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .list(let items, let ordered):
            VStack(alignment: .leading, spacing: Theme.spacingS) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: Theme.spacingS) {
                        listMarker(item, index: index, ordered: ordered)
                        Text(Self.attributed(item.text))
                            .font(Typography.body)
                            .lineSpacing(Theme.readingLineSpacing)
                            .foregroundStyle(
                                item.checked == true
                                    ? Theme.textTertiary : Theme.textPrimary)
                            .strikethrough(item.checked == true)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, CGFloat(item.level) * Theme.spacingXL)
                }
            }
        case .quote(let text):
            HStack(alignment: .top, spacing: Theme.spacingM) {
                Image(systemName: "quote.opening")
                    .font(Typography.symbol(Typography.caption))
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 0) {
                    Text(Self.attributed(text))
                        .font(Typography.body)
                        .lineSpacing(Theme.readingLineSpacing)
                        .foregroundStyle(Theme.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.vertical, Theme.spacingM)
            .padding(.horizontal, Theme.spacingL)
            .background(
                Theme.accentSoft,
                in: RoundedRectangle(
                    cornerRadius: Theme.radiusCard, style: .continuous))
            .fixedSize(horizontal: false, vertical: true)
        case .table(let header, let rows, let alignments):
            tableView(header: header, rows: rows, alignments: alignments)
        case .code(let language, let code):
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Theme.spacingS) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(Typography.symbol(Typography.micro))
                        .foregroundStyle(Theme.textTertiary)
                    Text((language ?? "代码").uppercased())
                        .font(Typography.micro.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Button {
                        Haptics.selection()
                        UIPasteboard.general.string = code
                        toast = .success("代码已复制")
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                            .font(Typography.micro)
                            .frame(minHeight: Theme.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityLabel("复制代码")
                }
                .padding(.horizontal, Theme.spacingL)
                .background(Theme.overlaySubtle)
                Divider()
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code)
                        .font(.system(.footnote, design: .monospaced))
                        .lineSpacing(3)
                        .foregroundStyle(Theme.textPrimary)
                        .textSelection(.enabled)
                        .padding(.horizontal, Theme.spacingL)
                        .padding(.vertical, Theme.spacingM)
                }
                .horizontalDragRegion()
                .edgeFadeMask()
            }
            .background(
                Theme.surface,
                in: RoundedRectangle(
                    cornerRadius: Theme.radiusCard, style: .continuous))
            .overlay {
                RoundedRectangle(
                    cornerRadius: Theme.radiusCard, style: .continuous)
                    .strokeBorder(Theme.borderSubtle, lineWidth: 1)
            }
            .clipShape(
                RoundedRectangle(
                    cornerRadius: Theme.radiusCard, style: .continuous))
            .cardShadow()
        case .image(let alt, let url):
            markdownImage(alt: alt, url: url)
        case .rule:
            HStack(spacing: Theme.spacingM) {
                Rectangle().fill(Theme.borderSubtle).frame(height: 1)
                Circle().fill(Theme.borderStrong).frame(width: 4, height: 4)
                Rectangle().fill(Theme.borderSubtle).frame(height: 1)
            }
            .padding(.vertical, Theme.spacingS)
        }
    }

    @ViewBuilder
    private func listMarker(
        _ item: ListItem, index: Int, ordered: Bool
    ) -> some View {
        if let checked = item.checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .font(Typography.secondary)
                .foregroundStyle(checked ? Theme.accent : Theme.textTertiary)
                .frame(minWidth: 22, alignment: .trailing)
        } else if ordered {
            Text("\(index + 1).")
                .font(Typography.body.monospacedDigit())
                .foregroundStyle(Theme.accent)
                .frame(minWidth: 22, alignment: .trailing)
        } else {
            Text(item.level == 0 ? "•" : "◦")
                .font(Typography.body)
                .foregroundStyle(Theme.accent)
                .frame(minWidth: 22, alignment: .trailing)
        }
    }

    // MARK: - Table

    private func tableView(
        header: [String], rows: [[String]],
        alignments: [TableAlignment]
    ) -> some View {
        let widths = Self.columnWidths(header: header, rows: rows)
        return ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                tableRow(
                    header, widths: widths, alignments: alignments,
                    isHeader: true, zebra: false)
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    Divider()
                    tableRow(
                        row, widths: widths, alignments: alignments,
                        isHeader: false, zebra: index % 2 == 1)
                }
            }
        }
        .horizontalDragRegion()
        .edgeFadeMask()
        .background(
            Theme.surface,
            in: RoundedRectangle(
                cornerRadius: Theme.radiusCard, style: .continuous))
        .overlay {
            RoundedRectangle(
                cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderSubtle, lineWidth: 1)
        }
        .clipShape(
            RoundedRectangle(
                cornerRadius: Theme.radiusCard, style: .continuous))
        .cardShadow()
    }

    private func tableRow(
        _ cells: [String], widths: [CGFloat],
        alignments: [TableAlignment], isHeader: Bool, zebra: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { index, cell in
                let alignment = index < alignments.count
                    ? alignments[index] : .leading
                Text(Self.attributed(cell))
                    .font(
                        isHeader
                            ? Typography.secondary.weight(.semibold)
                            : Typography.secondary)
                    .monospacedDigit()
                    .lineSpacing(2)
                    .foregroundStyle(
                        isHeader ? Theme.textPrimary : Theme.textSecondary)
                    .textSelection(.enabled)
                    .multilineTextAlignment(Self.textAlignment(alignment))
                    .frame(
                        width: index < widths.count ? widths[index] : 96,
                        alignment: Self.frameAlignment(alignment))
                    .padding(.horizontal, Theme.spacingM)
                    .padding(.vertical, Theme.spacingM)
            }
        }
        .background(
            isHeader
                ? Theme.accentSoft
                : (zebra ? Theme.overlaySubtle : Color.clear))
    }

    nonisolated static func textAlignment(
        _ alignment: TableAlignment
    ) -> TextAlignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    nonisolated static func frameAlignment(
        _ alignment: TableAlignment
    ) -> Alignment {
        switch alignment {
        case .leading: return .topLeading
        case .center: return .top
        case .trailing: return .topTrailing
        }
    }

    /// Column widths from the longest cell per column, clamped so a
    /// long prose cell wraps instead of stretching the table forever
    /// and short numeric columns stay compact.
    nonisolated static func columnWidths(
        header: [String], rows: [[String]]
    ) -> [CGFloat] {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        return (0..<columns).map { column in
            let longest = ([header] + rows)
                .compactMap { column < $0.count ? $0[column].count : nil }
                .max() ?? 0
            let estimated = CGFloat(longest) * 8.0 + 8.0
            return min(220.0, max(72.0, estimated))
        }
    }

    /// Numeric-looking cell (digits, separators, %, currency, sign)
    /// used to right-align data columns the author left unaligned.
    nonisolated static func isNumericCell(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        let allowed = CharacterSet(
            charactersIn: "0123456789.,%+-¥$€£/xX倍万亿")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
            && trimmed.contains(where: { $0.isNumber })
    }

    @ViewBuilder
    private func markdownImage(alt: String, url: String) -> some View {
        if let imageURL = URL(string: url) {
            AsyncImage(url: imageURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 320)
                        .clipShape(
                            RoundedRectangle(
                                cornerRadius: Theme.radiusCard,
                                style: .continuous))
                case .failure:
                    Label(alt.isEmpty ? "图片加载失败" : alt,
                          systemImage: "photo")
                        .font(Typography.caption)
                        .foregroundStyle(Theme.textTertiary)
                default:
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(alt)
        }
    }

    // MARK: - Parsing (pure, unit-tested)

    nonisolated static func blocks(of text: String) -> [Block] {
        var result: [Block] = []
        var paragraph: [String] = []
        var listItems: [ListItem] = []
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
                let declared = tableAlignments(lines[index + 1])
                var rows: [[String]] = []
                index += 2
                while index < lines.count {
                    let rowLine = lines[index]
                        .trimmingCharacters(in: .whitespaces)
                    guard rowLine.contains("|"), !rowLine.isEmpty else { break }
                    rows.append(tableCells(rowLine))
                    index += 1
                }
                result.append(.table(
                    header: header, rows: rows,
                    alignments: resolvedAlignments(
                        declared: declared, header: header, rows: rows)))
                continue
            }

            if let image = imageParts(trimmed) {
                flushAll()
                result.append(.image(alt: image.alt, url: image.url))
                index += 1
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

            if let item = listItem(line) {
                flushParagraph()
                flushQuote()
                if !listItems.isEmpty && listOrdered != item.ordered {
                    flushList()
                }
                listOrdered = item.ordered
                listItems.append(item.item)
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
        _ rawLine: String
    ) -> (item: ListItem, ordered: Bool)? {
        let indent = rawLine.prefix(while: { $0 == " " }).count
        let level = min(3, indent / 2)
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        for marker in ["- ", "* ", "+ "] where line.hasPrefix(marker) {
            var text = String(line.dropFirst(marker.count))
                .trimmingCharacters(in: .whitespaces)
            var checked: Bool?
            if text.hasPrefix("[ ] ") {
                checked = false
                text = String(text.dropFirst(4))
            } else if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") {
                checked = true
                text = String(text.dropFirst(4))
            }
            text = text.trimmingCharacters(in: .whitespaces)
            return text.isEmpty
                ? nil
                : (ListItem(text: text, level: level, checked: checked), false)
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
                return text.isEmpty
                    ? nil
                    : (ListItem(text: text, level: level), true)
            }
        }
        return nil
    }

    nonisolated private static func imageParts(
        _ line: String
    ) -> (alt: String, url: String)? {
        guard line.hasPrefix("!["), line.hasSuffix(")"),
              let closeBracket = line.firstIndex(of: "]"),
              line.index(after: closeBracket) < line.endIndex,
              line[line.index(after: closeBracket)] == "("
        else { return nil }
        let alt = String(line[line.index(line.startIndex, offsetBy: 2)..<closeBracket])
        let urlStart = line.index(closeBracket, offsetBy: 2)
        let url = String(line[urlStart..<line.index(before: line.endIndex)])
            .trimmingCharacters(in: .whitespaces)
        guard url.hasPrefix("http://") || url.hasPrefix("https://")
        else { return nil }
        return (alt, url)
    }

    nonisolated private static func tableAlignments(
        _ separatorLine: String
    ) -> [TableAlignment] {
        tableCells(separatorLine).map { cell in
            let hasLeading = cell.hasPrefix(":")
            let hasTrailing = cell.hasSuffix(":")
            if hasLeading && hasTrailing { return .center }
            if hasTrailing { return .trailing }
            return .leading
        }
    }

    /// Declared alignment wins; an undeclared column whose data cells
    /// are all numeric right-aligns like a spreadsheet.
    nonisolated static func resolvedAlignments(
        declared: [TableAlignment], header: [String], rows: [[String]]
    ) -> [TableAlignment] {
        (0..<header.count).map { column in
            let declaredAlignment = column < declared.count
                ? declared[column] : .leading
            if declaredAlignment != .leading { return declaredAlignment }
            let cells = rows.compactMap {
                column < $0.count ? $0[column] : nil
            }.filter { !$0.isEmpty }
            if !cells.isEmpty, cells.allSatisfy(isNumericCell) {
                return .trailing
            }
            return .leading
        }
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
        case .list(let items, _):
            return items.map(\.text).joined(separator: "\n")
        case .quote(let text): return text
        case .table(let header, let rows, _):
            return ([header] + rows).map { $0.joined(separator: " | ") }
                .joined(separator: "\n")
        case .code(_, let code): return code
        case .image(let alt, _): return alt
        case .rule: return ""
        }
    }

    /// 全部内联 Markdown 的唯一漏斗：命中 MarkdownParseCache 免重复解析。
    nonisolated static func attributed(_ markdown: String) -> AttributedString {
        styled(MarkdownParseCache.attributed(
            markdown, parse: MarkdownText.attributedUncached))
    }

    /// Link + inline-code styling applied after the parse cache, so
    /// dynamic colours resolve per render and never bake into the
    /// cached value across light/dark switches.
    nonisolated static func styled(
        _ source: AttributedString
    ) -> AttributedString {
        var result = source
        for run in source.runs {
            if run.link != nil {
                result[run.range].foregroundColor = Theme.accent
                result[run.range].underlineStyle = .single
            }
            if let intent = run.inlinePresentationIntent,
               intent.contains(.code) {
                result[run.range].backgroundColor = Theme.overlayPressed
                result[run.range].foregroundColor = Theme.textPrimary
                result[run.range].font = .system(
                    .footnote, design: .monospaced)
            }
        }
        return result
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


/// One territory of content that owns horizontal drags: Markdown
/// tables and code blocks scroll in both directions; a queued bubble
/// owns only its leftward swipe-to-delete.
struct HorizontalDragRegion: Equatable, Sendable {
    var frame: CGRect
    /// False for left-swipe-only owners (queued bubbles): a drag to
    /// the right still pops the page back instead of being eaten.
    var claimsRightward: Bool
}

/// Frames (global coordinates) of content that owns horizontal
/// drags — Markdown tables / code blocks and queued bubbles.
/// ChatView reads these to keep a horizontal drag that starts
/// inside such content with the content instead of the page
/// gestures (thread drawer / back).
struct HorizontalDragRegionsKey: PreferenceKey {
    static var defaultValue: [HorizontalDragRegion] = []
    static func reduce(
        value: inout [HorizontalDragRegion],
        nextValue: () -> [HorizontalDragRegion]
    ) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// Report this view's global frame as content-owned horizontal
    /// drag territory.
    func horizontalDragRegion(claimsRightward: Bool = true) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: HorizontalDragRegionsKey.self,
                    value: [HorizontalDragRegion(
                        frame: proxy.frame(in: .global),
                        claimsRightward: claimsRightward)])
            }
        }
    }

    /// Soft fade on both horizontal edges: the affordance that the
    /// content scrolls sideways, replacing the hidden indicator.
    func edgeFadeMask() -> some View {
        mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.04),
                    .init(color: .black, location: 0.96),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .leading, endPoint: .trailing)
        }
    }
}
