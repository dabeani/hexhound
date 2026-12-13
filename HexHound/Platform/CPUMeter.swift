// Debug builds only: the app's own CPU use and the phone's thermal state, logged every 10 s,
// so heat can be checked on a USB phone from the console (Instruments cannot always attach).
#if DEBUG
import Foundation
import Darwin

enum CPUMeter {
    /// CPU time used by this process so far, in seconds (user + system, all threads).
    static func cpuSeconds() -> Double {
        var info = rusage()
        getrusage(RUSAGE_SELF, &info)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return s(info.ru_utime) + s(info.ru_stime)
    }

    static func thermalName(_ s: ProcessInfo.ThermalState) -> String {
        switch s { case .nominal: "nominal"; case .fair: "fair"; case .serious: "serious"; case .critical: "critical"; @unknown default: "?" }
    }

    /// Logs "cpu NN% (thermal …)" every `everyS` seconds through `log`.
    @MainActor static func start(everyS: Double = 10, log: @escaping @MainActor (String) -> Void) {
        Task { @MainActor in
            var lastCPU = cpuSeconds(), lastAt = Date()
            while true {
                try? await Task.sleep(nanoseconds: UInt64(everyS * 1e9))
                let c = cpuSeconds(), now = Date()
                let pct = (c - lastCPU) / now.timeIntervalSince(lastAt) * 100
                lastCPU = c; lastAt = now
                log(String(format: "cpu %.1f%% (thermal %@)", pct, thermalName(ProcessInfo.processInfo.thermalState)))
            }
        }
    }
}
#endif
