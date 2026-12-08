import Foundation
import Darwin

struct QMPCommandError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// Bidirectional QMP client over QEMU's unix socket. It watches asynchronous
// lifecycle events (SHUTDOWN reason for restart handling, DEVICE_TRAY_MOVED
// for guest optical ejects) and also executes synchronous JSON commands such as
// query-block / eject / blockdev-change-medium without interfering with HMP.
final class QMPEventMonitor: @unchecked Sendable {
    private final class PendingRequest {
        let condition = NSCondition()
        var done = false
        var value: Any?
        var error: Error?
    }

    private let socketPath: String
    private let stateCondition = NSCondition()
    private let writeLock = NSLock()
    private var fd: Int32 = -1
    private var recordedReason: String?
    private var capabilitiesReady = false
    private var finished = false
    private var cancelled = false
    private var nextRequestID = 1
    private var pendingRequests: [Int: PendingRequest] = [:]

    var onTrayMoved: (@Sendable (String, Bool) -> Void)?

    init(socketPath: String) {
        self.socketPath = socketPath
    }

    // The SHUTDOWN reason seen on the event stream, if any arrived before the
    // stream closed.
    var shutdownReason: String? {
        stateCondition.lock()
        defer { stateCondition.unlock() }
        return recordedReason
    }

    private var isFinished: Bool {
        stateCondition.lock()
        defer { stateCondition.unlock() }
        return finished
    }

    func start() {
        DispatchQueue.global(qos: .utility).async {
            self.run()
        }
    }

    // Waits (up to the timeout) for the event stream to close, which happens
    // when QEMU exits, then returns the recorded SHUTDOWN reason. Called from
    // the process termination handler, so the wait is normally instant.
    func shutdownReasonAfterExit(timeout: TimeInterval) async -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isFinished {
                break
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return shutdownReason
    }

    // Executes a QMP command over the negotiated socket and waits for its JSON
    // response (`"return"` or `"error"`). Safe to call from background threads.
    func execute(
        _ command: String,
        arguments: [String: Any]? = nil,
        timeout: TimeInterval = 5.0
    ) throws -> Any {
        let deadline = Date().addingTimeInterval(timeout)

        stateCondition.lock()
        while !capabilitiesReady && !finished && !cancelled {
            if !stateCondition.wait(until: deadline) {
                break
            }
        }
        guard !cancelled, !finished, capabilitiesReady, fd >= 0 else {
            stateCondition.unlock()
            throw QMPCommandError("The Mac's control connection is not ready yet.")
        }
        let socketFD = fd
        let requestID = nextRequestID
        nextRequestID += 1
        let pending = PendingRequest()
        pendingRequests[requestID] = pending
        stateCondition.unlock()

        var payload: [String: Any] = [
            "execute": command,
            "id": requestID,
        ]
        if let arguments {
            payload["arguments"] = arguments
        }
        var serialized: Data
        do {
            serialized = try JSONSerialization.data(withJSONObject: payload, options: [])
        } catch {
            removePending(id: requestID)
            throw error
        }
        serialized.append(0x0A)

        if !writeAll(serialized, to: socketFD) {
            removePending(id: requestID)
            throw QMPCommandError("Could not send command to QEMU.")
        }

        pending.condition.lock()
        while !pending.done {
            if !pending.condition.wait(until: deadline) {
                break
            }
        }
        let resultValue = pending.value
        let resultError = pending.error
        let done = pending.done
        pending.condition.unlock()

        if !done {
            removePending(id: requestID)
            throw QMPCommandError("Timed out waiting for QEMU to respond to \(command).")
        }
        if let resultError {
            throw resultError
        }
        return resultValue ?? [:]
    }

    // Stops listening and unblocks the reader thread and pending callers.
    func cancel() {
        stateCondition.lock()
        cancelled = true
        let currentFD = fd
        stateCondition.broadcast()
        stateCondition.unlock()
        if currentFD >= 0 {
            shutdown(currentFD, SHUT_RDWR)
        }
        failAllPending(with: QMPCommandError("The Mac stopped before the command completed."))
    }

    private func run() {
        guard let socketFD = connectWithRetry() else {
            markFinished()
            return
        }

        stateCondition.lock()
        if cancelled {
            stateCondition.unlock()
            close(socketFD)
            markFinished()
            return
        }
        fd = socketFD
        stateCondition.unlock()

        // QMP delivers events only after capability negotiation. Using id=0 lets
        // handle(line:) distinguish the negotiation reply from command replies.
        let handshake = "{\"execute\":\"qmp_capabilities\",\"id\":0}\n"
        _ = writeAll(Data(handshake.utf8), to: socketFD)

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(socketFD, &chunk, chunk.count)
            if count <= 0 {
                break
            }
            buffer.append(contentsOf: chunk[0..<count])
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer.prefix(upTo: newline)
                buffer.removeSubrange(...newline)
                handle(line: line)
            }
        }

        close(socketFD)
        stateCondition.lock()
        fd = -1
        capabilitiesReady = false
        stateCondition.broadcast()
        stateCondition.unlock()
        failAllPending(with: QMPCommandError("The Mac's control connection closed."))
        markFinished()
    }

    private func handle(line: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            return
        }

        if let event = object["event"] as? String {
            let data = object["data"] as? [String: Any]
            if event == "SHUTDOWN", let reason = data?["reason"] as? String {
                stateCondition.lock()
                recordedReason = reason
                stateCondition.unlock()
            } else if event == "DEVICE_TRAY_MOVED",
                      let device = data?["device"] as? String,
                      let trayOpen = data?["tray-open"] as? Bool {
                onTrayMoved?(device, trayOpen)
            }
            return
        }

        guard let requestID = object["id"] as? Int else {
            return
        }

        if requestID == 0 {
            stateCondition.lock()
            capabilitiesReady = object["error"] == nil
            stateCondition.broadcast()
            stateCondition.unlock()
            return
        }

        stateCondition.lock()
        let pending = pendingRequests.removeValue(forKey: requestID)
        stateCondition.unlock()
        guard let pending else { return }

        pending.condition.lock()
        if let errDict = object["error"] as? [String: Any],
           let desc = errDict["desc"] as? String {
            pending.error = QMPCommandError(desc)
        } else {
            pending.value = object["return"] ?? [:]
        }
        pending.done = true
        pending.condition.broadcast()
        pending.condition.unlock()
    }

    private func removePending(id: Int) {
        stateCondition.lock()
        pendingRequests.removeValue(forKey: id)
        stateCondition.unlock()
    }

    private func failAllPending(with error: Error) {
        stateCondition.lock()
        let waiting = Array(pendingRequests.values)
        pendingRequests.removeAll()
        stateCondition.unlock()

        for pending in waiting {
            pending.condition.lock()
            if !pending.done {
                pending.error = error
                pending.done = true
                pending.condition.broadcast()
            }
            pending.condition.unlock()
        }
    }

    private func writeAll(_ data: Data, to socketFD: Int32) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        let bytes = Array(data)
        var sent = 0
        while sent < bytes.count {
            let count = bytes.withUnsafeBytes { rawBuffer in
                write(socketFD, rawBuffer.baseAddress!.advanced(by: sent), bytes.count - sent)
            }
            if count <= 0 {
                return false
            }
            sent += count
        }
        return true
    }

    private func markFinished() {
        stateCondition.lock()
        finished = true
        stateCondition.broadcast()
        stateCondition.unlock()
    }

    // QEMU creates the QMP server socket during startup, moments after the
    // process is spawned; retry briefly so the listener never misses it.
    private func connectWithRetry() -> Int32? {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            stateCondition.lock()
            let stop = cancelled
            stateCondition.unlock()
            if stop {
                return nil
            }
            if let socketFD = connectOnce() {
                return socketFD
            }
            usleep(100_000)
        }
        return nil
    }

    private func connectOnce() -> Int32? {
        let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
        if socketFD < 0 {
            return nil
        }

        var noSignal: Int32 = 1
        _ = setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout.size(ofValue: noSignal)))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        if socketPath.utf8.count > maxLen {
            close(socketFD)
            return nil
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { rawPtr in
            rawPtr.withMemoryRebound(to: CChar.self, capacity: maxLen + 1) { dest in
                _ = socketPath.withCString { src in
                    strncpy(dest, src, maxLen)
                }
            }
        }

        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connectResult = withUnsafePointer(to: &addr) { rawPtr in
            rawPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(socketFD, sa, length)
            }
        }
        if connectResult != 0 {
            close(socketFD)
            return nil
        }
        return socketFD
    }
}
