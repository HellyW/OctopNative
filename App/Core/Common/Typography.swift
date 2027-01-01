import SwiftUI

/// Type ramp — system text styles mapped onto the design spec's seven
/// steps. The system ladder already matches the spec sizes exactly
/// (title 28 / title3 20 / headline 17sb / body 17 / subheadline 15 /
/// footnote 13 / caption2 11), so Dynamic Type and accessibility
/// sizes come for free; no fixed-point fonts anywhere.
///
/// Numbers (times, usage, badges, latency) stay on these styles and
/// opt into tabular alignment at the call site with `.monospacedDigit()`.
enum Typography {
    /// 28 — page large titles.
    static let display: Font = .title
    /// 20 — section / card titles.
    static let title: Font = .title3
    /// 17 semibold — list row names, small headings.
    static let heading: Font = .headline
    /// 17 — body and chat reading text (pair with
    /// `Theme.readingLineSpacing` in bubbles).
    static let body: Font = .body
    /// 15 — supporting text.
    static let secondary: Font = .subheadline
    /// 13 — captions.
    static let caption: Font = .footnote
    /// 11 — micro labels, timestamps, badges.
    static let micro: Font = .caption2

    /// Markdown heading ladder, collapsed per spec (no level skips):
    /// H1 22 / H2 20 / H3 17.
    static func markdownHeading(level: Int) -> Font {
        switch level {
        case 1: return .title2.weight(.semibold)
        case 2: return .title3.weight(.semibold)
        default: return .headline
        }
    }

    /// SF Symbol glyph tier: one uniform weight (medium) over the
    /// ramp's point size — icon state is expressed through colour and
    /// fill variants, never heavier strokes, so chrome reads cut from
    /// a single die. Glyphs inside a Label ride the label's text style
    /// instead (exempt by definition).
    static func symbol(_ tier: Font) -> Font {
        tier.weight(.medium)
    }
}
