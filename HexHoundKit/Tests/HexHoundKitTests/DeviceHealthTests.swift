// Home's device card ratings and the two alarms (DeviceHealth.swift).
import Testing
@testable import HexHoundKit

@Suite("device health")
struct DeviceHealthTests {
    @Test func batteryFollowsTheLiPoCurve() {
        #expect(DeviceHealth.battery(mv: 4200)?.percent == 100)
        #expect(DeviceHealth.battery(mv: 3820)?.percent == 50)
        #expect(DeviceHealth.battery(mv: 3845)?.percent == 55)       // halfway 3820…3870
        #expect(DeviceHealth.battery(mv: 3000)?.percent == 0)
        #expect(DeviceHealth.battery(mv: 2900)?.percent == 0)
        #expect(DeviceHealth.battery(mv: 3740)?.level == .fair)       // 20 %
        #expect(DeviceHealth.battery(mv: 3600)?.level == .poor)
        #expect(DeviceHealth.battery(mv: 3980)?.level == .good)
    }

    @Test func absentAndExternalPower() {
        #expect(DeviceHealth.battery(mv: 0) == nil)
        #expect(DeviceHealth.battery(mv: 65535) == nil)
        let usb = DeviceHealth.battery(mv: 4900)!
        #expect(usb.external && usb.level == .good && usb.volts == 4.9)
    }

    @Test func linkChannelFirmwareAndHash() {
        #expect(DeviceHealth.bleLink(rssi: -60) == .good)
        #expect(DeviceHealth.bleLink(rssi: -80) == .fair)
        #expect(DeviceHealth.bleLink(rssi: -95) == .poor)
        #expect(DeviceHealth.bleLink(rssi: nil) == .unknown)
        #expect(DeviceHealth.bleLink(rssi: 0) == .unknown)              // iOS "not read yet"
        #expect(DeviceHealth.channel(noiseFloor: -118) == .good)
        #expect(DeviceHealth.channel(noiseFloor: -104) == .fair)
        #expect(DeviceHealth.channel(noiseFloor: -92) == .poor)
        #expect(DeviceHealth.firmwareNeeded(regionAsks: false, uplinkPing: false) == 8)
        #expect(DeviceHealth.firmwareNeeded(regionAsks: false, uplinkPing: true) == 12)
        #expect(DeviceHealth.firmwareNeeded(regionAsks: true, uplinkPing: true) == 13)
        #expect(!DeviceHealth.pathHashReady(0) && DeviceHealth.pathHashReady(1) && !DeviceHealth.pathHashReady(nil))
    }

    @Test func batteryAlarmFiresOnceAndRearmsAfterCharging() {
        var a = BatteryAlarm()
        do { let v = a.check(DeviceHealth.battery(mv: 3800)); #expect(!v) }                // 43 %
        do { let v = a.check(DeviceHealth.battery(mv: 3700)); #expect(v) }                 // 13 %: fires
        do { let v = a.check(DeviceHealth.battery(mv: 3690)); #expect(!v) }                // still low: quiet
        do { let v = a.check(DeviceHealth.battery(mv: 3730)); #expect(!v) }                // 18 %: wobble, not re-armed
        do { let v = a.check(DeviceHealth.battery(mv: 3700)); #expect(!v) }
        do { let v = a.check(DeviceHealth.battery(mv: 3760)); #expect(!v) }                // 27 %: re-armed
        do { let v = a.check(DeviceHealth.battery(mv: 3700)); #expect(v) }
        do { let v = a.check(DeviceHealth.battery(mv: 4900)); #expect(!v) }                // USB: never
    }

    @Test func linkAlarmOncePerOutage() {
        var a = LinkAlarm()
        do { let v = a.check(downAt: nil, now: 0); #expect(!v) }
        do { let v = a.check(downAt: 1000, now: 30_000); #expect(!v) }
        do { let v = a.check(downAt: 1000, now: 61_000); #expect(v) }
        do { let v = a.check(downAt: 1000, now: 120_000); #expect(!v) }
        do { let v = a.check(downAt: nil, now: 130_000); #expect(!v) }                     // back up: re-armed
        do { let v = a.check(downAt: 140_000, now: 200_000); #expect(v) }
    }
}
