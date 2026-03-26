import Foundation
import IOKit

final class LiveSMCService: SMCServiceProtocol, @unchecked Sendable {

    // MARK: - SMC Data Structure (80 bytes, matching AppleSMC kernel ABI)

    private struct SMCParamStruct {
        typealias Bytes32 = (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        )

        struct PLimitData {
            var version: UInt16 = 0
            var length: UInt16 = 0
            var cpuPLimit: UInt32 = 0
            var gpuPLimit: UInt32 = 0
            var memPLimit: UInt32 = 0
        }

        struct KeyInfo {
            var dataSize: UInt32 = 0
            var dataType: UInt32 = 0
            var dataAttributes: UInt8 = 0
        }

        var key: UInt32 = 0                   // 0-3
        var vers: UInt32 = 0                   // 4-7 (unused padding)
        var pLimitData = PLimitData()          // 8-23
        var keyInfo = KeyInfo()                // 28-39
        var padding: UInt16 = 0                // 40-41
        var result: UInt8 = 0                  // 42
        var status: UInt8 = 0                  // 43
        var data8: UInt8 = 0                   // 44 (command byte: 5=read, 6=write, 9=keyinfo)
        var data32: UInt32 = 0                 // 45-48
        var bytes: Bytes32 = (                 // 49-80 (actually 48-79, 32 bytes of data)
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        )
    }

    // MARK: - SMC Commands

    private enum SMCCommand: UInt8 {
        case readKeyInfo = 9
        case readBytes = 5
        case writeBytes = 6
    }

    // MARK: - State

    private var connection: io_connect_t = 0
    private var _isConnected = false
    private let queue = DispatchQueue(label: "com.codingstark.ChillrMacfan.smc", qos: .userInitiated)

    var isConnected: Bool { _isConnected }

    // MARK: - Connection

    func openConnection() async throws {
        guard !_isConnected else { return }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: SMCError.notConnected)
                    return
                }
                do {
                    try self.openConnectionSync()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func closeConnection() {
        guard _isConnected else { return }
        queue.sync {
            if connection != 0 {
                IOServiceClose(connection)
                connection = 0
            }
            _isConnected = false
        }
    }

    // MARK: - Read Operations

    func readTemperature(_ key: String) async throws -> Double {
        let (_, bytes, _) = try await smcRead(key)
        guard bytes.count >= 2 else { throw SMCError.keyNotFound(key) }
        let raw = Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        return Double(raw) / 256.0
    }

    func readFanCount() async throws -> Int {
        let (_, bytes, _) = try await smcRead("FNum")
        guard !bytes.isEmpty else { throw SMCError.keyNotFound("FNum") }
        return Int(bytes[0])
    }

    func readFanActualRPM(_ fanIndex: Int) async throws -> Int {
        try await readFanFloatRPM(fanKey("Ac", fanIndex))
    }

    func readFanMinRPM(_ fanIndex: Int) async throws -> Int {
        try await readFanFloatRPM(fanKey("Mn", fanIndex))
    }

    func readFanMaxRPM(_ fanIndex: Int) async throws -> Int {
        try await readFanFloatRPM(fanKey("Mx", fanIndex))
    }

    func readFanName(_ fanIndex: Int) async throws -> String {
        let (_, bytes, _) = try await smcRead(fanKey("ID", fanIndex))
        var nameBytes = bytes
        if let nullIdx = nameBytes.firstIndex(of: 0) {
            nameBytes = Array(nameBytes[..<nullIdx])
        }
        guard let name = String(bytes: nameBytes, encoding: .utf8), !name.isEmpty else {
            return "Fan \(fanIndex)"
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func readFanTargetRPM(_ fanIndex: Int) async throws -> Int {
        try await readFanFloatRPM(fanKey("Tg", fanIndex))
    }

    func readFanMode(_ fanIndex: Int) async throws -> FanMode {
        let (_, bytes, _) = try await smcRead(fanKey("Md", fanIndex))
        guard !bytes.isEmpty else { throw SMCError.keyNotFound(fanKey("Md", fanIndex)) }
        return bytes[0] == 1 ? .forced : .automatic
    }

    // MARK: - Write Operations

    func writeFanMode(_ fanIndex: Int, mode: FanMode) async throws {
        let kr = try await smcWrite(fanKey("Md", fanIndex), bytes: [mode == .forced ? 1 : 0])
        guard kr == kIOReturnSuccess else { throw SMCError.writeFailed(fanKey("Md", fanIndex)) }
    }

    func writeFanTargetRPM(_ fanIndex: Int, rpm: Int) async throws {
        let value = Float(rpm)
        var raw = value.bitPattern
        let bytes = withUnsafeBytes(of: &raw) { Array($0) }
        let kr = try await smcWrite(fanKey("Tg", fanIndex), bytes: bytes)
        guard kr == kIOReturnSuccess else { throw SMCError.writeFailed(fanKey("Tg", fanIndex)) }
    }

    // MARK: - Unlock / Lock

    func unlockFanControl() async throws {
        // Write Ftst = 1
        let ftstKr = try await smcWrite("Ftst", bytes: [1])
        guard ftstKr == kIOReturnSuccess else { throw SMCError.unlockFailed }

        // Wait for thermalmonitord to yield
        try? await Task.sleep(for: .milliseconds(500))

        // Retry F0Md = 1 until successful
        let fanCount = (try? await readFanCount()) ?? 1
        let deadline = ContinuousClock.now + .seconds(10)

        for i in 0..<fanCount {
            let modeKey = fanKey("Md", i)
            var unlocked = false

            while !unlocked && ContinuousClock.now < deadline {
                let kr = try await smcWrite(modeKey, bytes: [1])
                if kr == kIOReturnSuccess {
                    unlocked = true
                } else {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }

            if !unlocked {
                throw SMCError.unlockFailed
            }
        }
    }

    func lockFanControl() async throws {
        let fanCount = (try? await readFanCount()) ?? 1
        for i in 0..<fanCount {
            try? await writeFanMode(i, mode: .automatic)
        }
        try? await smcWrite("Ftst", bytes: [0])
    }

    // MARK: - Private

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
        }
    }

    private func openConnectionSync() throws {
        var iter: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("AppleSMC"),
            &iter
        )
        guard kr == kIOReturnSuccess else { throw SMCError.ioError(kern_return_t: kr) }

        let service = IOIteratorNext(iter)
        IOObjectRelease(iter)
        guard service != 0 else { throw SMCError.notConnected }

        var conn: io_connect_t = 0
        let kr2 = IOServiceOpen(service, mach_task_self_, 0, &conn)
        IOObjectRelease(service)
        guard kr2 == kIOReturnSuccess else { throw SMCError.ioError(kern_return_t: kr2) }

        self.connection = conn
        self._isConnected = true
    }

    private func smcRead(_ key: String) async throws -> (kern_return_t, [UInt8], UInt32) {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: SMCError.notConnected)
                    return
                }

                guard self._isConnected, self.connection != 0 else {
                    continuation.resume(throwing: SMCError.notConnected)
                    return
                }

                // Phase 1: Key info
                var input = SMCParamStruct()
                var output = SMCParamStruct()
                input.key = self.encodeKey(key)
                input.data8 = SMCCommand.readKeyInfo.rawValue

                let kr = self.callSMC(input: &input, output: &output)
                guard kr == kIOReturnSuccess else {
                    continuation.resume(throwing: SMCError.ioError(kern_return_t: kr))
                    return
                }

                let dataSize = output.keyInfo.dataSize
                guard dataSize > 0 else {
                    continuation.resume(throwing: SMCError.keyNotFound(key))
                    return
                }

                // Phase 2: Read data
                input.data8 = SMCCommand.readBytes.rawValue
                input.keyInfo.dataSize = dataSize

                let kr2 = self.callSMC(input: &input, output: &output)
                guard kr2 == kIOReturnSuccess else {
                    continuation.resume(throwing: SMCError.ioError(kern_return_t: kr2))
                    return
                }

                let bytes = withUnsafeBytes(of: output.bytes) { Array($0.prefix(Int(dataSize))) }
                continuation.resume(returning: (kIOReturnSuccess, bytes, dataSize))
            }
        }
    }

    private func smcWrite(_ key: String, bytes: [UInt8]) async throws -> kern_return_t {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: SMCError.notConnected)
                    return
                }

                guard self._isConnected, self.connection != 0 else {
                    continuation.resume(throwing: SMCError.notConnected)
                    return
                }

                // Key info first
                var input = SMCParamStruct()
                var output = SMCParamStruct()
                input.key = self.encodeKey(key)
                input.data8 = SMCCommand.readKeyInfo.rawValue

                let kr = self.callSMC(input: &input, output: &output)
                guard kr == kIOReturnSuccess else {
                    continuation.resume(throwing: SMCError.ioError(kern_return_t: kr))
                    return
                }

                // Write
                input.data8 = SMCCommand.writeBytes.rawValue
                input.keyInfo.dataSize = output.keyInfo.dataSize
                input.bytes = self.bytesToTuple(bytes)

                let writeResult = self.callSMC(input: &input, output: &output)
                guard writeResult == kIOReturnSuccess else {
                    continuation.resume(throwing: SMCError.writeFailed(key))
                    return
                }

                // Check SMC-level result (firmware may reject even when IOKit succeeds)
                if output.result != 0 {
                    continuation.resume(throwing: SMCError.writeFailed(key))
                } else {
                    continuation.resume(returning: kIOReturnSuccess)
                }
            }
        }
    }

    private func callSMC(input: inout SMCParamStruct, output: inout SMCParamStruct) -> kern_return_t {
        var outputSize = MemoryLayout<SMCParamStruct>.stride
        return IOConnectCallStructMethod(
            connection, 2,
            &input, MemoryLayout<SMCParamStruct>.stride,
            &output, &outputSize
        )
    }

    private func encodeKey(_ string: String) -> UInt32 {
        precondition(string.count == 4, "SMC key must be exactly 4 characters")
        return string.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private func bytesToTuple(_ array: [UInt8]) -> SMCParamStruct.Bytes32 {
        var padded = array + Array(repeating: 0, count: max(0, 32 - array.count))
        if padded.count > 32 { padded = Array(padded.prefix(32)) }
        return (
            padded[0], padded[1], padded[2], padded[3],
            padded[4], padded[5], padded[6], padded[7],
            padded[8], padded[9], padded[10], padded[11],
            padded[12], padded[13], padded[14], padded[15],
            padded[16], padded[17], padded[18], padded[19],
            padded[20], padded[21], padded[22], padded[23],
            padded[24], padded[25], padded[26], padded[27],
            padded[28], padded[29], padded[30], padded[31]
        )
    }

    private func readFanFloatRPM(_ key: String) async throws -> Int {
        let (_, bytes, _) = try await smcRead(key)
        guard bytes.count >= 4 else { throw SMCError.keyNotFound(key) }
        let raw = bytes.withUnsafeBytes { $0.load(as: Float32.self) }
        return Int(raw.rounded())
    }

    private func fanKey(_ suffix: String, _ fanIndex: Int) -> String {
        String(format: "F%d%@", fanIndex, suffix)
    }
}
