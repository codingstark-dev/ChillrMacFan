import Foundation
import Observation

@Observable
@MainActor
final class FanControlStore {

    private(set) var isDryRun = true
    private(set) var isLiveAvailable = false
    private(set) var liveConnectionError: String?

    var engine: FanControlEngine

    var connectionStatus: FanControlEngine.ConnectionStatus {
        engine.state.connectionStatus
    }

    var unlockStatus: FanControlEngine.UnlockStatus {
        engine.state.unlockStatus
    }

    var isEmergencyCooling: Bool {
        engine.state.isEmergencyCooling
    }

    var snapshot: ThermalSnapshot {
        engine.lastSnapshot
    }

    var controlMode: FanControlMode {
        get { engine.controlMode }
        set { Task { await engine.setControlMode(newValue) } }
    }

    var logEntries: [FanControlLogEntry] {
        engine.logEntries
    }

    var selectedSensorKey: String {
        get { engine.selectedSensorKey }
        set { engine.selectedSensorKey = newValue }
    }

    var fanProfile: FanCurveProfile {
        get { engine.fanProfiles[0] ?? FanCurveProfile(baseTemperature: 35, peakTemperature: 85) }
        set { engine.fanProfiles[0] = newValue }
    }

    var manualRPM: Int {
        get { engine.manualRPM[0] ?? 2000 }
        set { engine.setManualRPM(newValue, forFan: 0) }
    }

    private let simulatedService = SimulatedSMCService()
    private var liveService: LiveSMCService?

    init() {
        self.engine = FanControlEngine(service: SimulatedSMCService(), dryRun: true)
    }

    func connect() async {
        engine.dryRun = isDryRun

        if isDryRun {
            engine = FanControlEngine(service: simulatedService, dryRun: true)
            await engine.connect()
        } else {
            let live = LiveSMCService()
            liveService = live
            do {
                try await live.openConnection()
                isLiveAvailable = true
                liveConnectionError = nil
                let wasUnlocked = engine.state.unlockStatus == .unlocked
                engine = FanControlEngine(service: live, dryRun: false)
                await engine.connect()
                if wasUnlocked {
                    await engine.unlock()
                }
            } catch {
                isLiveAvailable = false
                liveConnectionError = error.localizedDescription
                engine = FanControlEngine(service: simulatedService, dryRun: true)
                engine.appendLog(.warning, "Live SMC unavailable (\(error.localizedDescription)), falling back to simulated mode")
                await engine.connect()
            }
        }
    }

    func disconnect() {
        engine.disconnect()
        liveService?.closeConnection()
    }

    func toggleDryRun() async {
        let wasConnected = engine.state.connectionStatus == .connected
        if wasConnected {
            engine.disconnect()
        }

        isDryRun.toggle()

        if isDryRun {
            liveService?.closeConnection()
            liveService = nil
            isLiveAvailable = false
            liveConnectionError = nil
            engine = FanControlEngine(service: simulatedService, dryRun: true)
        } else {
            let live = LiveSMCService()
            liveService = live
            do {
                try await live.openConnection()
                isLiveAvailable = true
                liveConnectionError = nil
                engine = FanControlEngine(service: live, dryRun: false)
            } catch {
                isLiveAvailable = false
                liveConnectionError = error.localizedDescription
                isDryRun = true
                engine = FanControlEngine(service: simulatedService, dryRun: true)
                engine.appendLog(.warning, "Live SMC unavailable (\(error.localizedDescription)), staying in dry-run mode")
            }
        }

        if wasConnected {
            await engine.connect()
        }
    }

    func unlock() async {
        engine.dryRun = isDryRun
        await engine.unlock()
    }

    func lock() async {
        await engine.lock()
    }

    func emergencyReset() async {
        await engine.emergencyReset()
    }

    func startControl() async {
        await engine.startControlLoop()
    }

    func stopControl() {
        engine.stopControlLoop()
    }

    func clearLog() {
        engine.clearLog()
    }

    func refresh() async {
        await engine.refreshSnapshot()
    }
}
