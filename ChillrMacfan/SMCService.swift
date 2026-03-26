import Foundation
import IOKit

protocol SMCServiceProtocol: Sendable {

    func openConnection() async throws

    func closeConnection()

    func readTemperature(_ key: String) async throws -> Double

    func readFanCount() async throws -> Int

    func readFanActualRPM(_ fanIndex: Int) async throws -> Int

    func readFanMinRPM(_ fanIn22dex: Int) async throws -> Int

    func readFanMaxRPM(_ fanIndex: Int) async throws -> Int

    func readFanName(_ fanIndex: Int) async throws -> String

    func readFanTargetRPM(_ fanIndex: Int) async throws -> Int

    func readFanMode(_ fanIndex: Int) async throws -> FanMode

    func writeFanMode(_ fanIndex: Int, mode: FanMode) async throws

    func writeFanTargetRPM(_ fanIndex: Int, rpm: Int) async throws

    func unlockFanControl() async throws

    func lockFanControl() async throws

    var isConnected: Bool { get }
}

enum SMCSensorKey: String, CaseIterable, Sendable {
    case cpuDie = "TC0D"
    case cpuHeatsink = "TC0H"
    case cpuProximity = "TC0P"
    case cpuCore = "TC0c"
    case cpuGpuProximity = "TC0G"
    case gpuDie = "TG0D"
    case gpuHeatsink = "TG0H"
    case gpuProximity = "TG0P"
    case ssdBay = "TH0P"
    case ambient = "TH0a"
    case memoryBank = "Tm0P"
    case powerSupply = "Tp0P"
    case wifiModule = "TW0P"

    var displayName: String {
        switch self {
        case .cpuDie: "CPU Die"
        case .cpuHeatsink: "CPU Heatsink"
        case .cpuProximity: "CPU Proximity"
        case .cpuCore: "CPU Core"
        case .cpuGpuProximity: "CPU/GPU Proximity"
        case .gpuDie: "GPU Die"
        case .gpuHeatsink: "GPU Heatsink"
        case .gpuProximity: "GPU Proximity"
        case .ssdBay: "SSD Bay"
        case .ambient: "Ambient"
        case .memoryBank: "Memory Bank"
        case .powerSupply: "Power Supply"
        case .wifiModule: "Wi-Fi Module"
        }
    }
}

final class SimulatedSMCService: SMCServiceProtocol, @unchecked Sendable {

    private let simulatedFanCount = 2
    private let minRPM = 1200
    private let maxRPM = 5800

    private var _isConnected = false
    var isConnected: Bool { _isConnected }

    private var fanModes: [Int: FanMode] = [:]
    private var fanTargets: [Int: Int] = [:]
    private var baseTemperatures: [String: Double] = [:]
    private var isUnlocked = false

    private var noiseSource: Double = 0
    private var noiseTimer: Timer?

    func openConnection() async throws {
        try await Task.sleep(for: .milliseconds(50))
        for i in 0..<simulatedFanCount {
            fanModes[i] = .automatic
            fanTargets[i] = 2000
        }
        initializeBaseTemperatures()
        startNoiseGeneration()
        _isConnected = true
    }

    func closeConnection() {
        stopNoiseGeneration()
        _isConnected = false
    }

    func readTemperature(_ key: String) async throws -> Double {
        guard _isConnected else { throw SMCError.notConnected }
        guard let base = baseTemperatures[key] else { throw SMCError.keyNotFound(key) }
        let variation = sin(Date().timeIntervalSinceReferenceDate * 0.1 + Double(hashValue(of: key)) * 0.01) * 2.0
        return base + variation + noiseSource * 0.5
    }

    func readFanCount() async throws -> Int {
        guard _isConnected else { throw SMCError.notConnected }
        return simulatedFanCount
    }

    func readFanActualRPM(_ fanIndex: Int) async throws -> Int {
        guard _isConnected else { throw SMCError.notConnected }
        guard fanIndex < simulatedFanCount else { throw SMCError.invalidFanIndex(fanIndex) }

        let mode = fanModes[fanIndex] ?? .automatic
        let target = fanTargets[fanIndex] ?? 2000

        let actual: Int
        if mode == .automatic {
            let avgTemp = baseTemperatures.values.isEmpty ? 45.0 : baseTemperatures.values.reduce(0, +) / Double(baseTemperatures.values.count)
            let autoTarget = FanCurveProfile(baseTemperature: 35, peakTemperature: 85)
                .targetRPM(minRPM: minRPM, maxRPM: maxRPM, currentTemperature: avgTemp)
            let rampDelta = Int.random(in: -50 ... 50)
            actual = Swift.max(minRPM, Swift.min(maxRPM, autoTarget + rampDelta))
        } else {
            let lag = Int.random(in: -30 ... 30)
            actual = Swift.max(minRPM, Swift.min(maxRPM, target + lag))
        }

        return actual
    }

    func readFanMinRPM(_ fanIndex: Int) async throws -> Int {
        guard _isConnected else { throw SMCError.notConnected }
        return minRPM
    }

    func readFanMaxRPM(_ fanIndex: Int) async throws -> Int {
        guard _isConnected else { throw SMCError.notConnected }
        return maxRPM
    }

    func readFanName(_ fanIndex: Int) async throws -> String {
        guard _isConnected else { throw SMCError.notConnected }
        guard fanIndex < simulatedFanCount else { throw SMCError.invalidFanIndex(fanIndex) }
        return fanIndex == 0 ? "Left Fan" : "Right Fan"
    }

    func readFanTargetRPM(_ fanIndex: Int) async throws -> Int {
        guard _isConnected else { throw SMCError.notConnected }
        return fanTargets[fanIndex] ?? 2000
    }

    func readFanMode(_ fanIndex: Int) async throws -> FanMode {
        guard _isConnected else { throw SMCError.notConnected }
        return fanModes[fanIndex] ?? .automatic
    }

    func writeFanMode(_ fanIndex: Int, mode: FanMode) async throws {
        guard _isConnected else { throw SMCError.notConnected }
        guard isUnlocked else { throw SMCError.locked }
        guard fanIndex < simulatedFanCount else { throw SMCError.invalidFanIndex(fanIndex) }
        fanModes[fanIndex] = mode
    }

    func writeFanTargetRPM(_ fanIndex: Int, rpm: Int) async throws {
        guard _isConnected else { throw SMCError.notConnected }
        guard isUnlocked else { throw SMCError.locked }
        guard fanIndex < simulatedFanCount else { throw SMCError.invalidFanIndex(fanIndex) }
        let clamped = Swift.max(minRPM, Swift.min(maxRPM, rpm))
        fanTargets[fanIndex] = clamped
    }

    func unlockFanControl() async throws {
        guard _isConnected else { throw SMCError.notConnected }
        try await Task.sleep(for: .milliseconds(200))
        isUnlocked = true
    }

    func lockFanControl() async throws {
        guard _isConnected else { throw SMCError.notConnected }
        for i in 0..<simulatedFanCount {
            fanModes[i] = .automatic
        }
        isUnlocked = false
    }

    private func initializeBaseTemperatures() {
        baseTemperatures = [
            SMCSensorKey.cpuDie.rawValue: 52.0,
            SMCSensorKey.cpuHeatsink.rawValue: 48.0,
            SMCSensorKey.cpuProximity.rawValue: 45.0,
            SMCSensorKey.cpuCore.rawValue: 55.0,
            SMCSensorKey.gpuDie.rawValue: 44.0,
            SMCSensorKey.gpuHeatsink.rawValue: 40.0,
            SMCSensorKey.gpuProximity.rawValue: 42.0,
            SMCSensorKey.ssdBay.rawValue: 38.0,
            SMCSensorKey.ambient.rawValue: 28.0,
            SMCSensorKey.memoryBank.rawValue: 36.0,
            SMCSensorKey.powerSupply.rawValue: 34.0,
            SMCSensorKey.wifiModule.rawValue: 32.0
        ]
    }

    private func startNoiseGeneration() {
        noiseTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.noiseSource = Double.random(in: -1.0 ... 1.0)
        }
    }

    private func stopNoiseGeneration() {
        noiseTimer?.invalidate()
        noiseTimer = nil
    }

    private func hashValue(of string: String) -> Int {
        var hash = 5381
        for char in string.unicodeScalars {
            hash = ((hash &<< 5) &+ hash) &+ Int(char.value)
        }
        return hash
    }

    deinit {
        stopNoiseGeneration()
    }
}

enum SMCError: LocalizedError, Sendable, Equatable {
    case notConnected
    case keyNotFound(String)
    case invalidFanIndex(Int)
    case locked
    case writeFailed(String)
    case unlockFailed
    case ioError(kern_return_t: Int32)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            "SMC service is not connected"
        case .keyNotFound(let key):
            "SMC key not found: \(key)"
        case .invalidFanIndex(let index):
            "Invalid fan index: \(index)"
        case .locked:
            "Fan control is locked. Unlock required before writing."
        case .writeFailed(let key):
            "Failed to write SMC key: \(key)"
        case .unlockFailed:
            "Failed to unlock fan control (Ftst). Is thermalmonitord running?"
        case .ioError(let code):
            "IOKit error: \(code)"
        }
    }
}
