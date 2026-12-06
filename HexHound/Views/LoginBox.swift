// The CoreScope login, the same in the setup and in Settings: email and password in boxes
// that plainly say "type here", one Log in button, and one line for what went wrong.
// The password is sent once for a device token and never kept, not even in the field.
import HexHoundKit
import SwiftUI

struct LoginBox: View {
    @Binding var email: String
    @Binding var password: String
    let busy: Bool
    let message: String
    var focus: FocusState<Bool>.Binding?
    let login: () -> Void

    private var ready: Bool { !busy && !email.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            box("envelope", empty: email.isEmpty) {
                TextField(tr("set.email"), text: $email, prompt: Text(tr("login.emailPrompt")).foregroundColor(Theme.muted.opacity(0.8)))
                    .textContentType(.username).keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focusedIf(focus)
            }
            box("key", empty: password.isEmpty) {
                SecureField(tr("set.password"), text: $password, prompt: Text(tr("login.passwordPrompt")).foregroundColor(Theme.muted.opacity(0.8)))
                    .textContentType(.password)
                    .onSubmit { if ready { login() } }
                    .focusedIf(focus)
            }
            Button(action: login) {
                HStack(spacing: 8) {
                    if busy { ProgressView() }
                    Label(tr("set.login"), systemImage: "person.badge.key")
                }
                .font(.body.weight(.semibold))
            }
            .buttonStyle(RadarButtonStyle())
            .disabled(!ready)
            if !message.isEmpty {
                Label(message, systemImage: "xmark.octagon.fill").font(.footnote).foregroundStyle(Theme.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
    }

    private func box<F: View>(_ icon: String, empty: Bool, @ViewBuilder _ field: () -> F) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(Theme.accent).frame(width: 20).accessibilityHidden(true)
            field()
        }
        .padding(12)
        .background(Theme.accent.opacity(empty ? 0.07 : 0.03))
        .overlay(Rectangle().stroke(empty ? Theme.accent : Theme.line,
                                    style: StrokeStyle(lineWidth: empty ? 1.5 : 1, dash: empty ? [6, 4] : [])))
    }
}

extension View {
    @ViewBuilder func focusedIf(_ f: FocusState<Bool>.Binding?) -> some View {
        if let f { focused(f) } else { self }
    }
}
