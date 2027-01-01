import SwiftUI

/// Approval / question card for a paused turn (`hitl_required` or a
/// history page's `hitl_pending`). Decisions must number exactly the
/// action requests; question answers travel as one `respond` decision.
struct HitlCardView: View {
    var request: HitlRequest
    var isAnswering: Bool
    var onDecide: ([HitlDecision]) -> Void

    @State private var selectedOptions: [Int: Set<String>] = [:]
    @State private var freeText: [Int: String] = [:]

    private var questions: [HitlQuestion] {
        request.actionRequests.flatMap { $0.questions }
    }

    private var isQuestionCard: Bool {
        !questions.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacingM) {
            HStack(spacing: Theme.spacingS) {
                Image(systemName: isQuestionCard ? "questionmark.circle.fill" : "hand.raised.fill")
                    .font(Typography.symbol(Typography.body))
                    .foregroundStyle(Theme.warning)
                    .frame(width: Theme.settingsIcon, height: Theme.settingsIcon)
                    .background(Theme.warningBackground, in: Circle())
                Text(isQuestionCard ? "需要你的回答" : "需要你的批准")
                    .font(Typography.heading)
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if isAnswering {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if let message = request.message, !message.isEmpty {
                Text(message)
                    .font(Typography.secondary)
                    .foregroundStyle(Theme.textSecondary)
            }

            if isQuestionCard {
                ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                    questionView(index: index, question: question)
                }
                Button {
                    Haptics.success()
                    onDecide([.respond(composedAnswer())])
                } label: {
                    Text("提交回答")
                        .frame(maxWidth: .infinity, minHeight: Theme.minTouchTarget)
                }
                .buttonStyle(.primaryAction)
                .disabled(isAnswering || !hasAnswer)
            } else {
                ForEach(Array(request.actionRequests.enumerated()), id: \.offset) { _, action in
                    VStack(alignment: .leading, spacing: Theme.spacingXS) {
                        Text(action.name)
                            .font(Typography.secondary.bold())
                        if !action.argsDisplayText.isEmpty {
                            Text(action.argsDisplayText)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(8)
                                .textSelection(.enabled)
                        }
                    }
                }
                HStack(spacing: Theme.spacingM) {
                    Button(role: .destructive) {
                        Haptics.error()
                        onDecide(repeated(.reject()))
                    } label: {
                        Text("拒绝")
                            .frame(maxWidth: .infinity, minHeight: Theme.minTouchTarget)
                    }
                    .buttonStyle(.secondaryAction)
                    Button {
                        Haptics.success()
                        onDecide(repeated(.approve()))
                    } label: {
                        Text("批准")
                            .frame(maxWidth: .infinity, minHeight: Theme.minTouchTarget)
                    }
                    .buttonStyle(.primaryAction)
                }
                .disabled(isAnswering)
            }
        }
        .padding(Theme.spacingL)
        .themeRaisedCard(radius: Theme.radiusCard)
    }

    @ViewBuilder
    private func questionView(index: Int, question: HitlQuestion) -> some View {
        VStack(alignment: .leading, spacing: Theme.spacingS) {
            if let header = question.header, !header.isEmpty {
                Text(header)
                    .font(Typography.caption.bold())
                    .foregroundStyle(Theme.textSecondary)
            }
            Text(question.question)
                .font(Typography.secondary)
            ForEach(question.options, id: \.label) { option in
                Button {
                    Haptics.selection()
                    toggle(option: option.label, questionIndex: index, multiSelect: question.multiSelect)
                } label: {
                    HStack(spacing: Theme.spacingS) {
                        Image(systemName: isSelected(option.label, index: index)
                              ? "checkmark.circle.fill" : "circle")
                            .font(Typography.symbol(Typography.secondary))
                            .foregroundStyle(isSelected(option.label, index: index)
                                             ? Theme.accent : Theme.textTertiary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.label)
                                .foregroundStyle(.primary)
                            if let description = option.description, !description.isEmpty {
                                Text(description)
                                    .font(Typography.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, Theme.spacingM)
                    .frame(minHeight: Theme.minTouchTarget)
                    .background(
                        isSelected(option.label, index: index)
                            ? Theme.overlaySubtle : Color.clear,
                        in: RoundedRectangle(
                            cornerRadius: Theme.radiusField,
                            style: .continuous))
                    .overlay {
                        RoundedRectangle(
                            cornerRadius: Theme.radiusField,
                            style: .continuous)
                            .strokeBorder(
                                isSelected(option.label, index: index)
                                    ? Theme.borderStrong : Theme.borderSubtle,
                                lineWidth: 1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            TextField("或直接输入回答", text: freeTextBinding(index), axis: .vertical)
                .lineLimit(1...3)
                .padding(.horizontal, Theme.spacingM)
                .padding(.vertical, Theme.spacingS)
                .background(
                    Theme.fill,
                    in: RoundedRectangle(
                        cornerRadius: Theme.radiusField, style: .continuous))
        }
    }

    private func freeTextBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: { freeText[index] ?? "" },
            set: { freeText[index] = $0 }
        )
    }

    private func isSelected(_ label: String, index: Int) -> Bool {
        selectedOptions[index]?.contains(label) ?? false
    }

    private func toggle(option label: String, questionIndex: Int, multiSelect: Bool) {
        var selected = selectedOptions[questionIndex] ?? []
        if selected.contains(label) {
            selected.remove(label)
        } else if multiSelect {
            selected.insert(label)
        } else {
            selected = [label]
        }
        selectedOptions[questionIndex] = selected
    }

    private var hasAnswer: Bool {
        questions.indices.allSatisfy { index in
            let hasSelection = !(selectedOptions[index]?.isEmpty ?? true)
            let hasText = !(freeText[index] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return hasSelection || hasText
        }
    }

    private func composedAnswer() -> String {
        let answers = questions.indices.map { index -> String in
            let text = (freeText[index] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
            return (selectedOptions[index] ?? []).sorted().joined(separator: ", ")
        }
        if answers.count == 1 {
            return answers[0]
        }
        return "Answered: " + answers.joined(separator: "; ")
    }

    /// One decision per action request, as the server requires.
    private func repeated(_ decision: HitlDecision) -> [HitlDecision] {
        let count = max(request.actionRequests.count, 1)
        return Array(repeating: decision, count: count)
    }
}
