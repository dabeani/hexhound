// Scan the operator's setup QR code: the camera looks for a QR code and hands its text
// to the caller (SetupImport.addressFromQR decides whether it is a setup address). No
// photo is taken or kept.
import AVFoundation
import HexHoundKit
import SwiftUI
import UIKit

struct QRScannerSheet: View {
    let onAddress: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var denied = AVCaptureDevice.authorizationStatus(for: .video) == .denied
    @State private var wrongCode = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if denied {
                    VStack(spacing: 14) {
                        Image(systemName: "camera.fill").font(.largeTitle).foregroundStyle(Theme.muted)
                        Text(tr("qr.denied")).multilineTextAlignment(.center).foregroundStyle(Theme.muted)
                        Button(tr("qr.openSettings")) {
                            if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                        }
                        .buttonStyle(RadarButtonStyle())
                    }
                    .padding(24)
                } else {
                    QRCameraView { text in
                        if let a = SetupImport.addressFromQR(text) {
                            freshHaptic.notificationOccurred(.success)
                            onAddress(a)
                            dismiss()
                        } else {
                            wrongCode = true
                        }
                    } onDenied: { denied = true }
                    .ignoresSafeArea()
                    // Aiming frame.
                    CornerTicks(len: 34)
                        .stroke(Theme.accent, lineWidth: 4)
                        .frame(width: 240, height: 240)
                        .shadow(color: Theme.accent, radius: 8)
                    VStack {
                        Spacer()
                        Text(wrongCode ? tr("qr.wrong") : tr("qr.hint"))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(wrongCode ? Theme.amber : .white)
                            .multilineTextAlignment(.center)
                            .padding(12)
                            .background(Color.black.opacity(0.7))
                            .padding(.bottom, 40)
                    }
                    .padding(.horizontal)
                }
            }
            .navigationTitle(tr("qr.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
            }
        }
    }
}

/// The camera preview with a QR detector. Reports each new code once.
private struct QRCameraView: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onDenied: () -> Void

    func makeUIViewController(context: Context) -> QRCameraController {
        let c = QRCameraController()
        c.onCode = onCode
        c.onDenied = onDenied
        return c
    }

    func updateUIViewController(_ c: QRCameraController, context: Context) {}
}

final class QRCameraController: UIViewController, @preconcurrency AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    var onDenied: (() -> Void)?
    // Started and stopped off the main thread, as Apple asks; used nowhere else.
    nonisolated(unsafe) private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private var last = ""

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async { ok ? self.configure() : self.onDenied?() }
            }
        default: onDenied?()
        }
    }

    private func configure() {
        guard let cam = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: cam),
              session.canAddInput(input) else { return }
        session.addInput(input)
        let out = AVCaptureMetadataOutput()
        guard session.canAddOutput(out) else { return }
        session.addOutput(out)
        out.setMetadataObjectsDelegate(self, queue: .main)
        out.metadataObjectTypes = [.qr]
        let p = AVCaptureVideoPreviewLayer(session: session)
        p.videoGravity = .resizeAspectFill
        p.frame = view.bounds
        view.layer.addSublayer(p)
        preview = p
        let s = session
        DispatchQueue.global(qos: .userInitiated).async { s.startRunning() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let s = session
        if s.isRunning { DispatchQueue.global(qos: .userInitiated).async { s.stopRunning() } }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let code = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue, code != last else { return }
        last = code
        onCode?(code)
    }
}
