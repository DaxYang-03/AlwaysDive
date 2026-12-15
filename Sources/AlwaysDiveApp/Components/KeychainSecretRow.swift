import SwiftUI

/// Credential presence state displayed cleanly without exposing secret values or key names.
enum SecretPresenceState: Equatable, Sendable {
    case savedInKeychain
    case providedByEnvironment
    case missing
}

/// Single-line credential row backed by macOS Keychain for native grouped forms.
struct KeychainSecretRow: View {
    let title: String
    let presence: SecretPresenceState
    var placeholder: String = "粘贴密钥"
    let onSave: (String) -> String?
    let onDelete: () -> String?

    @State private var draft = ""
    @State private var isEditing = false
    @State private var errorMessage: String?

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        LabeledContent(title) {
            if presence != .missing && !isEditing {
                HStack(spacing: 8) {
                    Text(presence == .savedInKeychain ? "已保存" : "已由环境变量提供")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    Button("更换") {
                        errorMessage = nil
                        isEditing = true
                    }
                    .controlSize(.small)

                    if presence == .savedInKeychain {
                        Button("清除", role: .destructive) {
                            errorMessage = onDelete()
                        }
                        .controlSize(.small)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    SecureField("", text: $draft, prompt: Text(placeholder))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 185)
                        .onSubmit(save)

                    Button("保存", action: save)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(trimmedDraft.isEmpty)

                    if isEditing {
                        Button("取消") {
                            draft = ""
                            errorMessage = nil
                            isEditing = false
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .help(errorMessage ?? "")
    }

    private func save() {
        guard !trimmedDraft.isEmpty else { return }
        if let error = onSave(trimmedDraft) {
            errorMessage = error
        } else {
            draft = ""
            errorMessage = nil
            isEditing = false
        }
    }
}
