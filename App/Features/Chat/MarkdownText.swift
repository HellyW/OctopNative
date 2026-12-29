import SwiftUI

/// Basic Markdown rendering with no third-party dependency: fenced code
/// blocks render monospaced in a horizontally scrolling card, everything
/// else goes through `AttributedString(markdown:)`.
struct MarkdownText: View {
    var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacingS) {
            ForEach(Array(Self.segments(of: text).enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .code(let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(Theme.spacingM)
                    }
                    .background(
                        Theme.cardBackground,
                        in: RoundedRectangle(
                            cornerRadius: Theme.radiusS, style: .continuous
                        )
                    )
                case .markdown(let markdown):
                    Text(Self.attributed(markdown))
                        .textSelection(.enabled)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    enum Segment: Equatable {
        case markdown(String)
        case code(String)
    }

    static func segments(of text: String) -> [Segment] {
        var result: [Segment] = []
        var current: [String] = []
        var inCode = false

        func flush() {
            let joined = current.joined(separator: "\n")
            current = []
            let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            result.append(inCode ? .code(joined) : .markdown(joined))
        }

        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                flush()
                inCode.toggle()
            } else {
                current.append(line)
            }
        }
        flush()
        if result.isEmpty {
            result = [.markdown(text)]
        }
        return result
    }

    static func attributed(_ markdown: String) -> AttributedString {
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
