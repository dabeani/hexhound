// Short audio cue on each mapped reception and the message chime (src/beeper.js). The
// tone is synthesised, no asset ships. The audio session is `.ambient` and mixes with
// other audio: a navigation app or music keeps playing, and the ring/silent switch is
// respected (a beep on every reception is not worth overriding the user's mute).
import AVFoundation
import Foundation

@MainActor
final class Beeper {
    static let freqHz = 880.0   // A5, a clear short "bloop"
    static let durMs = 90.0
    static let volume: Float = 0.15

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var started = false
    /// The audio hardware is woken for a beep and let go again this long after the last one:
    /// a running engine keeps it powered between beeps, for the whole drive.
    static let idleStopS = 4.0
    private var idleStop: Task<Void, Never>?
    /// The engine runs (tests).
    var running: Bool { started && engine.isRunning }
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!

    private func ensure() -> Bool {
        if started && engine.isRunning { return true }
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            if !started {
                engine.attach(player)
                engine.connect(player, to: engine.mainMixerNode, format: format)
            }
            try engine.start()
            started = true
            return true
        } catch {
            return false
        }
    }

    /// Plays one tone; false when audio is unavailable.
    @discardableResult
    func beep(freq: Double = freqHz, durMs: Double = durMs, volume: Float = volume) -> Bool {
        guard ensure() else { return false }
        let frames = AVAudioFrameCount(format.sampleRate * durMs / 1000)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames), let ch = buf.floatChannelData?[0] else { return false }
        buf.frameLength = frames
        let fade = min(Int(frames) / 4, Int(format.sampleRate * 0.005)) // 5 ms ramps: no click
        for i in 0..<Int(frames) {
            var env: Float = 1
            if i < fade { env = Float(i) / Float(fade) } else if i > Int(frames) - fade { env = Float(Int(frames) - i) / Float(fade) }
            ch[i] = sin(Float(2 * .pi * freq * Double(i) / format.sampleRate)) * volume * env
        }
        player.scheduleBuffer(buf, completionHandler: nil)
        if !player.isPlaying { player.play() }
        scheduleIdleStop(after: durMs / 1000)
        return true
    }

    private func scheduleIdleStop(after s: Double) {
        idleStop?.cancel()
        idleStop = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((s + Self.idleStopS) * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.stopNow()
        }
    }

    /// Lets the audio hardware sleep; the next beep starts it again.
    func stopNow() {
        idleStop?.cancel(); idleStop = nil
        guard started else { return }
        player.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    /// The direct-message chime: two rising tones (app.js MSG_CHIME).
    func chime() {
        beep(freq: 660, durMs: 120)
        Task { @MainActor in
            await sleepNs(160_000_000)
            self.beep(freq: 990, durMs: 160)
        }
    }
}

private func sleepNs(_ ns: UInt64) async { try? await Task.sleep(nanoseconds: ns) }
