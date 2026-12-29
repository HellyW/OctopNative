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
                    .foregroundStyle(Theme.warning)
                Text(isQuestionCard ? "需要你的回答" : "需要你的批准")
                    .font(.headline)
                Spacer()
                if isAnswering {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if let message = request.message, !message.isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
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
                .buttonStyle(.borderedProminent)
                .disabled(isAnswering || !hasAnswer)
            } else {
                ForEach(Array(request.actionRequests.enumerated()), id: \.offset) { _, action in
                    VStack(alignment: .leading, spacing: Theme.spacingXS) {
                        Text(action.name)
                            .font(.subheadline.bold())
                        if !action.argsDisplayText.isEmpty {
                            Text(action.argsDisplayText)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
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
                    .buttonStyle(.bordered)
                    Button {
                        Haptics.success()
                        onDecide(repeated(.approve()))
                    } label: {
                        Text("批准")
                            .frame(maxWidth: .infinity, minHeight: Theme.minTouchTarget)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .disabled(isAnswering)
            }
        }
        .padding(Theme.spacingL)
        .background(
            Theme.warningBackground,
            in: RoundedRectangle(cornerRadius: Theme.radiusL, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: Theme.radiusL, style: .continuous)
                .stroke(Theme.warning.opacity(0.35), lineWidth: 1)
        }
    }

    @ViewBuilder
    private func questionView(index: Int, question: HitlQuestion) -> some View {
        VStack(alignment: .leading, spacing: Theme.spacingS) {
            if let header = question.header, !header.isEmpty {
                Text(header)
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
            }
            Text(question.question)
                .font(.subheadline)
            ForEach(question.options, id: \.label) { option in
                Button {
                    Haptics.selection()
                    toggle(option: option.label, questionIndex: index, multiSelect: question.multiSelect)
                } label: {
                    HStack(spacing: Theme.spacingS) {
                        Image(systemName: isSelected(option.label, index: index)
                              ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isSelected(option.label, index: index)
                                             ? Theme.accent : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.label)
                                .foregroundStyle(.primary)
                            if let description = option.description, !description.isEmpty {
                                Text(description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .frame(minHeight: Theme.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            TextField("或直接输入回答", text: freeTextBinding(index), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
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
