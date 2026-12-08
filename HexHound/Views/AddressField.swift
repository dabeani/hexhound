// An input that says plainly "type here": a title, one sentence on what it is and where to
// get it, a dashed cyan box while empty with "Type here…" inside, an example under it, a paste button,
// and one status line under it (missing / not an address / what will be used).
import HexHoundKit
import SwiftUI
import UIKit

struct AddressField: View {
    let title: String
    let help: String
    let example: String
    @Binding var text: String
    /// What to say under the box; nil says nothing.
    var status: (level: HealthLevel, text: String)?
    var keyboard: UIKeyboardType = .URL
    var focus: FocusState<Bool>.Binding?
    /// With a topic the explanation moves into a "?" beside the title.
    var topic: HelpTopic?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let topic {
                HStack {
                    Text(title).font(.headline).foregroundStyle(Theme.accent)
                    Spacer()
                    HelpButton(topic)
                }
            } else {
                Text(title).font(.headline).foregroundStyle(Theme.accent)
                Text(help).font(.footnote).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Image(systemName: "pencil.line").foregroundStyle(Theme.accent).accessibilityHidden(true)
                field
                if text.isEmpty {
                    Button { text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" } label: {
                        Label(tr("addr.paste"), systemImage: "doc.on.clipboard").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(tr("addr.paste"))
                } else {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.muted) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(tr("addr.clear"))
                }
            }
            .padding(12)
            .background(Theme.accent.opacity(text.isEmpty ? 0.07 : 0.03))
            .overlay(
                Rectangle().stroke(text.isEmpty ? Theme.accent : Theme.line,
                                   style: StrokeStyle(lineWidth: text.isEmpty ? 1.5 : 1, dash: text.isEmpty ? [6, 4] : []))
            )
            Text(tr("addr.example.fmt", example)).font(.caption).foregroundStyle(Theme.muted)
                .lineLimit(1).minimumScaleFactor(0.7)
            if let s = status {
                Label(s.text, systemImage: icon(s.level))
                    .font(.footnote)
                    .foregroundStyle(s.level.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder private var field: some View {
        let f = TextField(title, text: $text, prompt: Text(tr("addr.prompt")).foregroundColor(Theme.muted.opacity(0.8)))
            .keyboardType(keyboard)
            .textContentType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        if let focus { f.focused(focus) } else { f }
    }

    private func icon(_ l: HealthLevel) -> String {
        switch l {
        case .good: return "checkmark.circle.fill"
        case .fair: return "exclamationmark.circle"
        case .poor: return "xmark.octagon.fill"
        case .unknown: return "info.circle"
        }
    }
}

extension AddressField {
    /// The CoreScope box, the same in setup and Settings.
    static func corescope(_ text: Binding<String>, focus: FocusState<Bool>.Binding? = nil) -> AddressField {
        let v = text.wrappedValue.trimmingCharacters(in: .whitespaces)
        let origin = ConfigLoader.webOrigin(v)
        let status: (HealthLevel, String) = v.isEmpty ? (.fair, tr("cs.status.empty"))
            : origin.isEmpty ? (.poor, tr("cs.status.bad"))
            : (.good, tr("cs.status.ok.fmt", origin))
        return AddressField(title: tr("cs.title"), help: tr("cs.help"), example: "map.yourmesh.org",
                            text: text, status: status, focus: focus, topic: .corescope)
    }
}
