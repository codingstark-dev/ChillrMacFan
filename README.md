# ChillrMacfan

Apple Silicon fan controller for macOS. Manual RPM control, sensor-based curves, and real-time thermal monitoring via SMC.

## Features

- **Three control modes** — Automatic, Manual (fixed RPM), Sensor Curve (temperature-based)
- **Real-time monitoring** — Fan RPM gauges and 13 temperature sensors (CPU, GPU, SSD, ambient, etc.)
- **Dry-run mode** — Simulated SMC service for testing without touching hardware
- **Emergency cooling** — Auto max-RPM override when temps exceed 96°C
- **Activity log** — Timestamped info/warning/error entries
- **Liquid Glass UI** — macOS Tahoe design language with `glassEffect` materials

## Requirements

- macOS 26 Tahoe or later
- Apple Silicon Mac (M1+)
- Xcode 16+

## Build

```bash
open ChillrMacfan.xcodeproj
```

Build and run from Xcode. The app defaults to dry-run mode — toggle **Live Mode** in the toolbar to control actual fans.

## Architecture

| File | Purpose |
|---|---|
| `FanControlEngine.swift` | Core control loop, state management, safety policies |
| `FanControlStore.swift` | Observable store bridging engine to SwiftUI views |
| `FanControlModels.swift` | Data models (fan snapshots, curves, sensors, logging) |
| `SMCService.swift` | SMC protocol + simulated service for dry-run |
| `LiveSMCService.swift` | Real SMC access via IOKit (`AppleSMC` kernel driver) |
| `ContentView.swift` | SwiftUI interface — cards, gauges, controls |

## Safety

- RPM values are always clamped to each fan's min/max range
- Emergency cooling activates at 96°C (configurable via `FanSafetyPolicy`)
- Unlock/lock cycle restores fans to macOS automatic control
- Emergency Reset button reverts all fans immediately

## Usage

1. Launch the app — starts in dry-run mode with simulated fans
2. Click **Unlock Fan Control** to take over fan management
3. Choose a mode:
   - **Automatic** — Returns fans to macOS default behavior
   - **Manual** — Set a fixed RPM with the stepper (1200–5800)
   - **Sensor Curve** — Fans ramp linearly based on a selected temperature sensor
4. Click **Start** to begin the control loop
5. **Reset** reverts everything and locks the SMC

