import SwiftUI

/// Shared text field: 50 pt quiet fill block with a brand focus ring.
/// One implementation for every sign-in / server / MFA input so the
/// keyboard experience is identical across screens.
struct FormTextField: View {
    var title: String?
    var placeholder: String
    @Binding var text: String
    var isSecure: Bool = false
    var keyboard: UIKeyboardType = .default
    var contentType: UITextContentType?
    var autocapitalization: TextInputAutocapitalization?
    var submitLabel: SubmitLabel = .done
    var onSubmit: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    /// Pass a parent `@FocusState` binding to drive focus from the
    /// outside (e.g. auto-focus the username after the server step);
    /// nil keeps focus private to the field.
    var isFocused: FocusState<Bool>.Binding? = nil

    @FocusState private var internalFocus: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fieldIsFocused: Bool {
        isFocused?.wrappedValue ?? internalFocus
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacingXS) {
            if let title {
                Text(title)
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            field
                .focused(isFocused ?? $internalFocus)
                // Environment-driven traits sit on the shared chain so
                // the secure branch keeps keyboard/content behaviour
                // (e.g. .password autofill) identical to the plain one.
                .keyboardType(keyboard)
                .textContentType(contentType)
                .textInputAutocapitalization(autocapitalization)
                .autocorrectionDisabled()
                .padding(.horizontal, Theme.spacingM)
                .frame(minHeight: Theme.minTouchTarget + 6)
                .background(
                    Theme.fill,
                    in: RoundedRectangle(
                        cornerRadius: Theme.radiusField, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(
                        cornerRadius: Theme.radiusField, style: .continuous)
                        .strokeBorder(
                            fieldIsFocused ? Theme.accent : Theme.borderSubtle,
                            lineWidth: fieldIsFocused ? 1.5 : 1
                        )
                        .animation(
                            Theme.quick(reduceMotion: reduceMotion),
                            value: fieldIsFocused
                        )
                }
                .onChange(of: fieldIsFocused) { _, newValue in
                    onFocusChange?(newValue)
                }
        }
    }

    @ViewBuilder
    private var field: some View {
        if isSecure {
            SecureField(placeholder, text: $text)
                .submitLabel(submitLabel)
                .onSubmit { onSubmit?() }
        } else {
            TextField(placeholder, text: $text)
                .submitLabel(submitLabel)
                .onSubmit { onSubmit?() }
        }
    }
}
