import Foundation
import Observation

@Observable
@MainActor
final class FanControlEngine {

    struct FanControlState: Sendable {
        var connectionStatus: ConnectionStatus = .disconnected
        var unlockStatus: UnlockStatus = .locked
        var isEmergencyCooling: Bool = false

        static let idle = FanControlState()
    }

    enum ConnectionStatus: String, Sendable {
        case disconnected, connecting, connected, error
    }

    enum UnlockStatus: String, Sendable {
        case locked, unlocking, unlocked
    }

    private let service: SMCServiceProtocol
    private let safetyPolicy: FanSafetyPolicy

    var dryRun: Bool

    private var controlTask: Task<Void, Never>?
    private var isRunning = false

    private(set) var state: FanControlState = .idle
    private(set) var logEntries: [FanControlLogEntry] = []
    private(set) var lastSnapshot: ThermalSnapshot = .empty

    var controlMode: FanControlMode = .automatic
    var fanProfiles: [Int: FanCurveProfile] = [:]
    var selectedSensorKey: String = SMCSensorKey.cpuDie.rawValue
    var manualRPM: [Int: Int] = [:]
    var pollingInterval: Duration = .seconds(3)

    init(service: SMCServiceProtocol, safetyPolicy: FanSafetyPolicy = .init(), dryRun: Bool = true) {
        self.service = service
        self.safetyPolicy = safetyPolicy
        self.dryRun = dryRun
    }

    func connect() async {
        state.connectionStatus = .connecting
        appendLog(.info, "Connecting to SMC service...")

        do {
            try await service.openConnection()
            state.connectionStatus = .connected
            appendLog(.info, "Connected to SMC service successfully")

            let fanCount = try await service.readFanCount()
            for i in 0..<fanCount {
                if fanProfiles[i] == nil {
                    fanProfiles[i] = FanCurveProfile(baseTemperature: 35, peakTemperature: 85)
                }
                if manualRPM[i] == nil {
                    manualRPM[i] = 2000
                }
            }
            appendLog(.info, "Detected \(fanCount) fan(s)")
            await refreshSnapshot()
        } catch {
            state.connectionStatus = .error
            appendLog(.error, "Connection failed: \(error.localizedDescription)")
        }
    }

    func disconnect() {
        stopControlLoop()
        service.closeConnection()
        state = .idle
        appendLog(.info, "Disconnected from SMC service")
    }

    func unlock() async {
        guard state.connectionStatus == .connected else {
            appendLog(.warning, "Cannot unlock: not connected")
            return
        }

        state.unlockStatus = .unlocking
        appendLog(.info, dryRun ? "[DRY-RUN] Simulating fan control unlock (Ftst=1)" : "Requesting fan control unlock (Ftst=1)...")

        do {
            try await service.unlockFanControl()
            state.unlockStatus = .unlocked
            appendLog(.info, dryRun ? "[DRY-RUN] Fan control unlocked" : "Fan control unlocked successfully")
        } catch {
            state.unlockStatus = .locked
            appendLog(.error, "Unlock failed: \(error.localizedDescription)")
        }
    }

    func lock() async {
        guard state.unlockStatus == .unlocked else { return }

        appendLog(.info, dryRun ? "[DRY-RUN] Releasing fan control (Ftst=0)" : "Releasing fan control (Ftst=0)...")

        do {
            try await service.lockFanControl()
            state.unlockStatus = .locked
            state.isEmergencyCooling = false
            controlMode = .automatic
            appendLog(.info, dryRun ? "[DRY-RUN] Fan control released — system resumed" : "Fan control released — system resumed")
            await refreshSnapshot()
        } catch {
            appendLog(.error, "Lock failed: \(error.localizedDescription)")
        }
    }

    func emergencyReset() async {
        appendLog(.warning, "EMERGENCY RESET — reverting all fans to automatic")
        stopControlLoop()

        if state.unlockStatus == .unlocked {
            do {
                let fanCount = try await service.readFanCount()
                for i in 0..<fanCount {
                    try await service.writeFanMode(i, mode: .automatic)
                    try await service.writeFanTargetRPM(i, rpm: 2000)
                }
                try await service.lockFanControl()
                appendLog(.info, "All fans reverted to automatic mode")
            } catch {
                appendLog(.error, "Emergency reset write failed: \(error.localizedDescription)")
            }
        }

        state.unlockStatus = .locked
        state.isEmergencyCooling = false
        controlMode = .automatic
        await refreshSnapshot()
    }

    func startControlLoop() async {
        guard !isRunning else { return }
        guard state.unlockStatus == .unlocked else {
            appendLog(.warning, "Cannot start control loop: fan control is locked")
            return
        }

        isRunning = true
        appendLog(.info, "Control loop started — mode: \(controlMode.rawValue), dry-run: \(dryRun)")

        controlTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.controlCycle()
                try? await Task.sleep(for: self.pollingInterval)
            }
        }
    }

    func stopControlLoop() {
        controlTask?.cancel()
        controlTask = nil
        isRunning = false
        appendLog(.info, "Control loop stopped")
    }

    func setManualRPM(_ rpm: Int, forFan fanIndex: Int) {
        manualRPM[fanIndex] = rpm
    }

    func setControlMode(_ mode: FanControlMode) async {
        let previous = controlMode
        controlMode = mode

        if mode == .automatic && previous != .automatic {
            stopControlLoop()
            if state.unlockStatus == .unlocked {
                do {
                    let fanCount = try await service.readFanCount()
                    for i in 0..<fanCount {
                        try await service.writeFanMode(i, mode: .automatic)
                    }
                    appendLog(.info, dryRun ? "[DRY-RUN] Switched to automatic mode" : "Switched to automatic mode")
                } catch {
                    appendLog(.error, "Failed to set automatic mode: \(error.localizedDescription)")
                }
            }
        }

        await refreshSnapshot()
    }

    func clearLog() {
        logEntries.removeAll()
    }

    func refreshSnapshot() async {
        guard state.connectionStatus == .connected else { return }

        do {
            let fanCount = try await service.readFanCount()
            var fans: [FanSnapshot] = []

            for i in 0..<fanCount {
                let name = try await service.readFanName(i)
                let mode = try await service.readFanMode(i)
                let actual = try await service.readFanActualRPM(i)
                let minR = try await service.readFanMinRPM(i)
                let maxR = try await service.readFanMaxRPM(i)
                let target = try await service.readFanTargetRPM(i)

                fans.append(FanSnapshot(
                    id: i, name: name, mode: mode,
                    minRPM: minR, maxRPM: maxR,
                    targetRPM: target, actualRPM: actual
                ))
            }

            var temps: [TemperatureSnapshot] = []
            for sensor in SMCSensorKey.allCases {
                if let celsius = try? await service.readTemperature(sensor.rawValue) {
                    temps.append(TemperatureSnapshot(
                        id: sensor.rawValue, key: sensor.rawValue,
                        name: sensor.displayName, celsius: celsius
                    ))
                }
            }

            lastSnapshot = ThermalSnapshot(
                timestamp: .now, fans: fans,
                temperatures: temps,
                isUnlockActive: state.unlockStatus == .unlocked
            )
        } catch {
            appendLog(.error, "Snapshot refresh failed: \(error.localizedDescription)")
        }
    }

    private func controlCycle() async {
        guard state.unlockStatus == .unlocked else { return }

        await refreshSnapshot()

        if safetyPolicy.needsEmergencyCooling(temperatures: lastSnapshot.temperatures) {
            await handleEmergencyCooling()
            return
        }

        switch controlMode {
        case .automatic:
            return
        case .manual:
            await applyManualMode()
        case .sensorCurve:
            await applySensorCurveMode()
        }

        await refreshSnapshot()
    }

    private func applyManualMode() async {
        guard !dryRun else {
            appendLog(.info, "[DRY-RUN] Would set manual RPM values")
            return
        }

        do {
            let fanCount = try await service.readFanCount()
            for i in 0..<fanCount {
                guard let rpm = manualRPM[i] else { continue }
                let fanSnap = FanSnapshot(id: i, name: "", mode: .forced, minRPM: 1200, maxRPM: 5800, targetRPM: rpm, actualRPM: rpm)
                let clamped = safetyPolicy.clampedRPM(rpm, for: fanSnap)
                try await service.writeFanMode(i, mode: .forced)
                try await service.writeFanTargetRPM(i, rpm: clamped)
            }
        } catch {
            appendLog(.error, "Manual mode write failed: \(error.localizedDescription)")
        }
    }

    private func applySensorCurveMode() async {
        let selectedTemp = lastSnapshot.temperatures
            .first(where: { $0.key == selectedSensorKey })?.celsius ?? 45.0

        do {
            let fanCount = try await service.readFanCount()
            for i in 0..<fanCount {
                let profile = fanProfiles[i] ?? FanCurveProfile(baseTemperature: 35, peakTemperature: 85)
                let minR = try await service.readFanMinRPM(i)
                let maxR = try await service.readFanMaxRPM(i)

                let target = profile.targetRPM(minRPM: minR, maxRPM: maxR, currentTemperature: selectedTemp)
                let fanSnap = FanSnapshot(id: i, name: "", mode: .forced, minRPM: minR, maxRPM: maxR, targetRPM: target, actualRPM: target)
                let clamped = safetyPolicy.clampedRPM(target, for: fanSnap)

                if !dryRun {
                    try await service.writeFanMode(i, mode: .forced)
                    try await service.writeFanTargetRPM(i, rpm: clamped)
                } else {
                    appendLog(.info, "[DRY-RUN] Fan \(i): \(clamped) RPM (temp: \(String(format: "%.1f", selectedTemp))°C)")
                }
            }
        } catch {
            appendLog(.error, "Sensor curve write failed: \(error.localizedDescription)")
        }
    }

    private func handleEmergencyCooling() async {
        guard !state.isEmergencyCooling else { return }
        state.isEmergencyCooling = true
        appendLog(.error, "CRITICAL: Temperature exceeded \(String(format: "%.0f", safetyPolicy.criticalTemperature))°C — emergency cooling activated")

        if !dryRun {
            do {
                let fanCount = try await service.readFanCount()
                for i in 0..<fanCount {
                    let maxR = try await service.readFanMaxRPM(i)
                    try await service.writeFanMode(i, mode: .forced)
                    try await service.writeFanTargetRPM(i, rpm: maxR)
                }
                appendLog(.warning, "All fans set to maximum RPM for emergency cooling")
            } catch {
                appendLog(.error, "Emergency cooling write failed: \(error.localizedDescription)")
            }
        }
    }

    func appendLog(_ level: LogLevel, _ message: String) {
        let entry = FanControlLogEntry(level: level, message: message)
        logEntries.append(entry)
        if logEntries.count > 500 {
            logEntries.removeFirst(logEntries.count - 500)
        }
    }
}
