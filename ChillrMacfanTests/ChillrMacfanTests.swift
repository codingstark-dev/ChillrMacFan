import Foundation
import Testing
@testable import ChillrMacfan

struct FanCurveProfileTests {

    @Test func targetRPM_atOrBelowBase_returnsMin() {
        let profile = FanCurveProfile(baseTemperature: 35, peakTemperature: 85)
        #expect(profile.targetRPM(minRPM: 1200, maxRPM: 5800, currentTemperature: 20) == 1200)
        #expect(profile.targetRPM(minRPM: 1200, maxRPM: 5800, currentTemperature: 35) == 1200)
    }

    @Test func targetRPM_atOrAbovePeak_returnsMax() {
        let profile = FanCurveProfile(baseTemperature: 35, peakTemperature: 85)
        #expect(profile.targetRPM(minRPM: 1200, maxRPM: 5800, currentTemperature: 85) == 5800)
        #expect(profile.targetRPM(minRPM: 1200, maxRPM: 5800, currentTemperature: 110) == 5800)
    }

    @Test func targetRPM_midRange_interpolates() {
        let profile = FanCurveProfile(baseTemperature: 35, peakTemperature: 85)
        let mid = profile.targetRPM(minRPM: 1200, maxRPM: 5800, currentTemperature: 60)
        let expected: Double = 1200.0 + (5800.0 - 1200.0) * ((60.0 - 35.0) / (85.0 - 35.0))
        #expect(mid == Int(expected.rounded()))
    }

    @Test func targetRPM_equalMinMax_returnsMin() {
        let profile = FanCurveProfile(baseTemperature: 35, peakTemperature: 85)
        #expect(profile.targetRPM(minRPM: 2000, maxRPM: 2000, currentTemperature: 70) == 2000)
    }

    @Test func normalizedTemperatures_clampsBaseAndPeak() {
        let profile = FanCurveProfile(baseTemperature: 10, peakTemperature: 120)
        let result = profile.normalizedTemperatures()
        #expect(result.base == 20.0)
        #expect(result.peak == 110.0)
    }

    @Test func normalizedTemperatures_peakHigherThanBase() {
        let profile = FanCurveProfile(baseTemperature: 80, peakTemperature: 30)
        let result = profile.normalizedTemperatures()
        #expect(result.peak >= result.base + 1.0)
    }
}

struct FanSafetyPolicyTests {

    @Test func clampedRPM_withinRange_returnsSame() {
        let policy = FanSafetyPolicy()
        let fan = FanSnapshot(id: 0, name: "Test", mode: .forced, minRPM: 1200, maxRPM: 5800, targetRPM: 3000, actualRPM: 3000)
        #expect(policy.clampedRPM(3000, for: fan) == 3000)
    }

    @Test func clampedRPM_belowMin_returnsMin() {
        let policy = FanSafetyPolicy()
        let fan = FanSnapshot(id: 0, name: "Test", mode: .forced, minRPM: 1200, maxRPM: 5800, targetRPM: 500, actualRPM: 500)
        #expect(policy.clampedRPM(500, for: fan) == 1200)
    }

    @Test func clampedRPM_aboveMax_returnsMax() {
        let policy = FanSafetyPolicy()
        let fan = FanSnapshot(id: 0, name: "Test", mode: .forced, minRPM: 1200, maxRPM: 5800, targetRPM: 7000, actualRPM: 7000)
        #expect(policy.clampedRPM(7000, for: fan) == 5800)
    }

    @Test func needsEmergencyCooling_belowThreshold_false() {
        let policy = FanSafetyPolicy(criticalTemperature: 96.0)
        let temps = [
            TemperatureSnapshot(id: "TC0D", key: "TC0D", name: "CPU", celsius: 80.0),
            TemperatureSnapshot(id: "TG0D", key: "TG0D", name: "GPU", celsius: 70.0)
        ]
        #expect(!policy.needsEmergencyCooling(temperatures: temps))
    }

    @Test func needsEmergencyCooling_atThreshold_true() {
        let policy = FanSafetyPolicy(criticalTemperature: 96.0)
        let temps = [
            TemperatureSnapshot(id: "TC0D", key: "TC0D", name: "CPU", celsius: 96.0)
        ]
        #expect(policy.needsEmergencyCooling(temperatures: temps))
    }

    @Test func needsEmergencyCooling_aboveThreshold_true() {
        let policy = FanSafetyPolicy(criticalTemperature: 96.0)
        let temps = [
            TemperatureSnapshot(id: "TC0D", key: "TC0D", name: "CPU", celsius: 105.0)
        ]
        #expect(policy.needsEmergencyCooling(temperatures: temps))
    }

    @Test func needsEmergencyCooling_emptyTemps_false() {
        let policy = FanSafetyPolicy()
        #expect(!policy.needsEmergencyCooling(temperatures: []))
    }
}

struct SimulatedSMCServiceTests {

    @Test func connectAndReadFanCount() async throws {
        let service = SimulatedSMCService()
        try await service.openConnection()
        let count = try await service.readFanCount()
        #expect(count == 2)
        service.closeConnection()
    }

    @Test func readTemperature_returnsPositiveValue() async throws {
        let service = SimulatedSMCService()
        try await service.openConnection()
        let temp = try await service.readTemperature("TC0D")
        #expect(temp > 0)
        service.closeConnection()
    }

    @Test func readFanRPM_withinBounds() async throws {
        let service = SimulatedSMCService()
        try await service.openConnection()
        let minR = try await service.readFanMinRPM(0)
        let maxR = try await service.readFanMaxRPM(0)
        let actual = try await service.readFanActualRPM(0)
        #expect(actual >= minR)
        #expect(actual <= maxR)
        service.closeConnection()
    }

    @Test func writeWithoutUnlock_throwsLocked() async throws {
        let service = SimulatedSMCService()
        try await service.openConnection()
        do {
            try await service.writeFanTargetRPM(0, rpm: 3000)
            Issue.record("Expected SMCError.locked but write succeeded")
        } catch {
            #expect(String(describing: error).contains("locked"))
        }
        service.closeConnection()
    }

    @Test func unlockAndWrite_thenLock() async throws {
        let service = SimulatedSMCService()
        try await service.openConnection()

        try await service.unlockFanControl()
        try await service.writeFanMode(0, mode: .forced)
        try await service.writeFanTargetRPM(0, rpm: 3500)

        let mode = try await service.readFanMode(0)
        #expect(mode == .forced)

        let target = try await service.readFanTargetRPM(0)
        #expect(target == 3500)

        try await service.lockFanControl()

        let autoMode = try await service.readFanMode(0)
        #expect(autoMode == .automatic)

        service.closeConnection()
    }

    @Test func readFromDisconnected_throwsNotConnected() async {
        let service = SimulatedSMCService()
        do {
            _ = try await service.readFanCount()
            Issue.record("Expected notConnected error")
        } catch {
            #expect((error as? any LocalizedError).map(\.localizedDescription)?.contains("not connected") == true)
        }
    }

    @Test func lockResetsFanModeToAutomatic() async throws {
        let service = SimulatedSMCService()
        try await service.openConnection()
        try await service.unlockFanControl()
        try await service.writeFanMode(0, mode: .forced)
        try await service.lockFanControl()

        let mode = try await service.readFanMode(0)
        #expect(mode == .automatic)

        service.closeConnection()
    }
}
