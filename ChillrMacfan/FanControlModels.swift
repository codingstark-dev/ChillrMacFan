import Foundation

enum FanControlMode: String, CaseIterable, Identifiable, Sendable {
    case automatic = "Automatic"
    case manual = "Manual"
    case sensorCurve = "Sensor Curve"

    var id: Self { self }
}

enum FanMode: String, Sendable {
    case automatic
    case forced
}

struct FanSnapshot: Identifiable, Hashable, Sendable {
    let id: Int
    var name: String
    var mode: FanMode
    var minRPM: Int
    var maxRPM: Int
    var targetRPM: Int
    var actualRPM: Int
}

struct TemperatureSnapshot: Identifiable, Hashable, Sendable {
    let id: String
    var key: String
    var name: String
    var celsius: Double
}

struct ThermalSnapshot: Sendable {
    var timestamp: Date
    var fans: [FanSnapshot]
    var temperatures: [TemperatureSnapshot]
    var isUnlockActive: Bool

    static let empty = ThermalSnapshot(timestamp: .now, fans: [], temperatures: [], isUnlockActive: false)
}

struct FanCurveProfile: Hashable, Sendable {
    var baseTemperature: Double
    var peakTemperature: Double

    func targetRPM(minRPM: Int, maxRPM: Int, currentTemperature: Double) -> Int {
        guard maxRPM > minRPM else { return minRPM }
        let normalized = normalizedTemperatures()

        if currentTemperature <= normalized.base {
            return minRPM
        }
        if currentTemperature >= normalized.peak {
            return maxRPM
        }

        let span = normalized.peak - normalized.base
        if span <= 0 {
            return minRPM
        }

        let progress = (currentTemperature - normalized.base) / span
        let interpolated = Double(minRPM) + (Double(maxRPM - minRPM) * progress)
        return Int(interpolated.rounded())
    }

    func normalizedTemperatures() -> (base: Double, peak: Double) {
        let safeBase = baseTemperature.clamped(to: 20.0 ... 95.0)
        let safePeak = max(peakTemperature.clamped(to: 30.0 ... 110.0), safeBase + 1.0)
        return (safeBase, safePeak)
    }
}

struct FanSafetyPolicy: Hashable, Sendable {
    nonisolated init(criticalTemperature: Double = 96.0) {
        self.criticalTemperature = criticalTemperature
    }
    var criticalTemperature: Double

    func clampedRPM(_ rpm: Int, for fan: FanSnapshot) -> Int {
        rpm.clamped(to: fan.minRPM ... fan.maxRPM)
    }

    func needsEmergencyCooling(temperatures: [TemperatureSnapshot]) -> Bool {
        temperatures.contains(where: { $0.celsius >= criticalTemperature })
    }
}

enum LogLevel: String, Sendable {
    case info
    case warning
    case error
}

struct FanControlLogEntry: Identifiable, Hashable, Sendable {
    let id: UUID
    let timestamp: Date
    let level: LogLevel
    let message: String

    init(level: LogLevel, message: String, timestamp: Date = .now) {
        self.id = UUID()
        self.timestamp = timestamp
        self.level = level
        self.message = message
    }
}

struct SensorCatalog {
    static let defaults: [(key: String, name: String)] = [
        ("TC0D", "CPU Die"),
        ("TC0H", "CPU Heatsink"),
        ("TC0P", "CPU Proximity"),
        ("TC0c", "CPU Core"),
        ("TC0G", "CPU GPU Proximity"),
        ("TG0D", "GPU Die"),
        ("TG0H", "GPU Heatsink"),
        ("TG0P", "GPU Proximity"),
        ("TH0P", "SSD Bay"),
        ("TH0a", "Ambient"),
        ("Tm0P", "Memory Bank"),
        ("Tp0P", "Power Supply"),
        ("TW0P", "Wi-Fi Module")
    ]
}

extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
