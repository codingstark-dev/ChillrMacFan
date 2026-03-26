import SwiftUI

struct ContentView: View {

    @State private var store = FanControlStore()

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                headerSection
                fanCardsSection
                temperaturesSection
                logSection
            }
            .padding(24)
        }
        .task {
            await store.connect()
        }
        .onDisappear {
            store.disconnect()
        }
    }

    private var headerSection: some View {
        VStack(spacing: 16) {
            HStack {
                HStack(spacing: 10) {
                    Image(systemName: "fanblades")
                        .font(.system(size: 28, weight: .semibold))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ChillrMacfan")
                            .font(.title.bold())
                        Text("Apple Silicon Fan Controller")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                HStack(spacing: 12) {
                    statusIndicator
                    dryRunToggle
                    emergencyResetButton
                }
            }

            controlBar
        }
    }

    private var statusIndicator: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var statusColor: Color {
        switch store.connectionStatus {
        case .connected:
            store.unlockStatus == .unlocked ? .green : .orange
        case .connecting:
            .yellow
        case .error:
            .red
        case .disconnected:
            .gray
        }
    }

    private var statusText: String {
        switch store.connectionStatus {
        case .connected:
            store.unlockStatus == .unlocked ? "Active" : "Connected (Locked)"
        case .connecting:
            "Connecting..."
        case .error:
            "Error"
        case .disconnected:
            "Disconnected"
        }
    }

    private var dryRunToggle: some View {
        Button {
            Task {
                await store.toggleDryRun()
                if store.isDryRun {
                    store.stopControl()
                }
            }
        } label: {
            Label(store.isDryRun ? "Dry Run" : "Live Mode", systemImage: store.isDryRun ? "shield.lefthalf.filled" : "bolt.fill")
                .font(.caption)
                .foregroundStyle(store.isDryRun ? Color.secondary : Color.orange)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var emergencyResetButton: some View {
        Button(role: .destructive) {
            Task { await store.emergencyReset() }
        } label: {
            Label("Reset", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
        }
        .buttonStyle(.glassProminent)
        .tint(.red)
        .controlSize(.small)
        .disabled(store.connectionStatus != .connected)
    }

    private var controlBar: some View {
        HStack(spacing: 12) {
            if store.connectionStatus == .connected {
                if store.unlockStatus == .unlocked {
                    unlockControls
                } else {
                    unlockButton
                }
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var unlockButton: some View {
        Button {
            Task { await store.unlock() }
        } label: {
            Label("Unlock Fan Control", systemImage: "lock.open.fill")
                .font(.subheadline.bold())
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .glassEffect(.regular.tint(.blue).interactive())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var unlockControls: some View {
        GlassEffectContainer(spacing: 16) {
            HStack(spacing: 16) {
                modePicker
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .glassEffect()

                if store.controlMode == .manual {
                    manualRPMControl
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .glassEffect()
                } else if store.controlMode == .sensorCurve {
                    sensorCurveControl
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .glassEffect()
                }

                startStopButton
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .glassEffect(.regular.tint(isRunningColor).interactive())
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: store.controlMode)
    }

    private var isRunningColor: Color {
        store.controlMode != .automatic ? .red : .green
    }

    private var modePicker: some View {
        Picker("Mode", selection: $store.controlMode) {
            ForEach(FanControlMode.allCases) { mode in
                Text(mode.rawValue).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    @ViewBuilder
    private var manualRPMControl: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Target RPM")
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Stepper("\(store.manualRPM)", value: $store.manualRPM, in: 1200...5800, step: 100)
                    .frame(width: 120)
                    .font(.system(.body, design: .monospaced).bold())
            }
        }
    }

    @ViewBuilder
    private var sensorCurveControl: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Curve Sensor")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Picker("Sensor", selection: $store.selectedSensorKey) {
                ForEach(SMCSensorKey.allCases, id: \.rawValue) { sensor in
                    Text(sensor.displayName).tag(sensor.rawValue)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }

    @ViewBuilder
    private var startStopButton: some View {
        let isRunning = store.controlMode != .automatic
        Button {
            if isRunning {
                store.stopControl()
            } else {
                Task { await store.startControl() }
            }
        } label: {
            Label(isRunning ? "Stop" : "Start", systemImage: isRunning ? "stop.fill" : "play.fill")
                .font(.subheadline.bold())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var fanCardsSection: some View {
        if !store.snapshot.fans.isEmpty {
            Label("Fans", systemImage: "fanblades")
                .font(.headline)
                .padding(.leading, 4)

            GlassEffectContainer(spacing: 16) {
                HStack(spacing: 16) {
                    ForEach(store.snapshot.fans) { fan in
                        FanCardView(
                            fan: fan,
                            unlockActive: store.unlockStatus == .unlocked,
                            isDryRun: store.isDryRun,
                            emergencyCooling: store.isEmergencyCooling
                        )
                        .padding(16)
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 16))
                    }
                }
            }
        } else if store.connectionStatus == .connected {
            HStack {
                Spacer()
                ProgressView("Loading fan data...")
                    .padding()
                Spacer()
            }
        }
    }

    @ViewBuilder
    private var temperaturesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Temperature Sensors", systemImage: "thermometer.medium")
                .font(.headline)

            GlassEffectContainer(spacing: 8) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180))], spacing: 8) {
                    ForEach(store.snapshot.temperatures) { temp in
                        TemperatureRowView(temperature: temp)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 10))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var logSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Activity Log", systemImage: "list.bullet.rectangle")
                    .font(.headline)
                Spacer()
                if !store.logEntries.isEmpty {
                    Button("Clear") {
                        store.clearLog()
                    }
                    .font(.caption)
                    .buttonStyle(.plain)
                }
            }

            if store.logEntries.isEmpty {
                Text("No activity yet.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(16)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(store.logEntries.reversed()) { entry in
                            LogEntryView(entry: entry)
                        }
                    }
                }
                .frame(maxHeight: 200)
            }
        }
    }
}

struct FanCardView: View {
    let fan: FanSnapshot
    let unlockActive: Bool
    let isDryRun: Bool
    let emergencyCooling: Bool

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(fan.name)
                        .font(.headline)
                    Text(fan.mode == .automatic ? "Auto" : "Manual")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if unlockActive {
                    Circle()
                        .fill(isDryRun ? .orange : .green)
                        .frame(width: 8, height: 8)
                }
            }

            VStack(spacing: 8) {
                rpmGauge(
                    value: fan.actualRPM,
                    min: fan.minRPM,
                    max: fan.maxRPM,
                    label: "Actual",
                    color: emergencyCooling ? .red : Color.accentColor
                )

                if fan.mode == .forced {
                    rpmGauge(
                        value: fan.targetRPM,
                        min: fan.minRPM,
                        max: fan.maxRPM,
                        label: "Target",
                        color: .orange
                    )
                }

                HStack {
                    Text("\(fan.minRPM)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Text("\(fan.maxRPM)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func rpmGauge(value: Int, min: Int, max: Int, label: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Text("\(value)")
                .font(.system(.title, design: .monospaced).bold())
                .foregroundStyle(color)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(.quaternary)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(color.gradient)
                        .frame(width: gaugeWidth(geo.size.width, value: value, min: min, max: max))
                }
            }
            .frame(height: 4)

            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func gaugeWidth(_ totalWidth: CGFloat, value: Int, min: Int, max: Int) -> CGFloat {
        guard max > min else { return 0 }
        let ratio = CGFloat(Swift.max(0, Swift.min(value, max) - min)) / CGFloat(max - min)
        return totalWidth * ratio
    }
}

struct TemperatureRowView: View {
    let temperature: TemperatureSnapshot

    var body: some View {
        HStack {
            Text(temperature.name)
                .font(.caption)
            Spacer()
            Text(String(format: "%.1f°C", temperature.celsius))
                .font(.system(.caption, design: .monospaced).bold())
                .foregroundStyle(tempColor)
        }
    }

    private var tempColor: Color {
        switch temperature.celsius {
        case ..<40: .green
        case 40..<60: .yellow
        case 60..<80: .orange
        default: .red
        }
    }
}

struct LogEntryView: View {
    let entry: FanControlLogEntry

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: entry.level.icon)
                .font(.caption2)
                .foregroundStyle(entry.level.color)
                .frame(width: 14)

            Text(entry.message)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            Spacer()

            Text(entry.timestamp, style: .time)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }
}

extension LogLevel {
    var icon: String {
        switch self {
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle"
        case .error: "xmark.octagon"
        }
    }

    var color: Color {
        switch self {
        case .info: .secondary
        case .warning: .orange
        case .error: .red
        }
    }
}

#Preview {
    ContentView()
}
