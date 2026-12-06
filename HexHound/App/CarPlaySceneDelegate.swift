// CarPlay (driving-task app): HexHound on the car's screen — capture running or not, this
// session's numbers, link and upload state, and Start / Stop. Nothing to read while
// driving beyond a few numbers; everything else stays on the phone.
//
// Needs the CarPlay driving-task entitlement (com.apple.developer.carplay-driving-task),
// which Apple grants on request: until then only simulator builds carry it
// (HexHound/HexHound-Simulator.entitlements, see docs/carplay.md), and on a phone this
// scene is simply never created.
import CarPlay
import HexHoundKit
import UIKit

@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var controller: CPInterfaceController?
    private var template: CPInformationTemplate?
    private var shown: [String] = []

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController) {
        controller = interfaceController
        let t = CPInformationTemplate(title: "HexHound", layout: .twoColumn, items: [], actions: [])
        template = t
        interfaceController.setRootTemplate(t, animated: false, completion: nil)
        let model = AppModel.shared
        model.carPlay = self
        Task { await model.start(); self.refresh() }
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        if AppModel.shared.carPlay === self { AppModel.shared.carPlay = nil }
        controller = nil
        template = nil
    }

    /// Called from the model's tick (via publishWidgetState); only redraws on change.
    func refresh() {
        guard let t = template else { return }
        let m = AppModel.shared
        let rows: [(String, String)] = [
            (tr("cp.status"), m.connected ? tr("cp.capturing") : m.connecting ? tr("step.connecting") : tr("cp.idle")),
            (tr("set.companion"), m.connected ? (m.companionName.isEmpty ? "—" : m.companionName) : "—"),
            (tr("home.receptions"), "\(m.cRx)"),
            (tr("home.hexCells"), "\(m.cHex)"),
            (tr("home.nodes"), "\(m.cNodes)"),
            (tr("la.pending"), "\(m.pendingCount)"),
            (tr("cp.link"), m.connected ? (m.bleLinkUp() ? tr("la.linkUp") : tr("la.linkDown")) : "—"),
            (tr("dev.battery"), m.connected ? (m.device.battery.map { $0.external ? tr("dev.external") : "\($0.percent) %" } ?? "—") : "—"),
            (tr("cp.upload"), m.uploadDot == .ok ? tr("la.uploading") : tr("la.notUploading")),
        ]
        let key = rows.map { $0.0 + "=" + $0.1 } + [m.connected ? "1" : "0"]
        guard key != shown else { return }
        shown = key
        t.items = rows.map { CPInformationItem(title: $0.0, detail: $0.1) }
        if m.connected {
            t.actions = [CPTextButton(title: tr("cp.stop"), textStyle: .cancel) { _ in
                Task { @MainActor in _ = await AppModel.shared.stopCaptureExternally() }
            }]
        } else {
            t.actions = [CPTextButton(title: tr("cp.start"), textStyle: .confirm) { [weak self] _ in
                Task { @MainActor in
                    if case .needsCompanion = await AppModel.shared.startCaptureExternally() { self?.alert(tr("cp.pickOnPhone")) }
                    self?.refresh()
                }
            }]
        }
    }

    private func alert(_ text: String) {
        let a = CPAlertTemplate(titleVariants: [text], actions: [CPAlertAction(title: tr("tip.ok"), style: .default) { [weak self] _ in
            self?.controller?.dismissTemplate(animated: true, completion: nil)
        }])
        controller?.presentTemplate(a, animated: true, completion: nil)
    }
}
