import Darwin
import XCTest
@testable import Nook

@MainActor
final class HookSocketPermissionCleanupTests: XCTestCase {
    func testStopClosesEveryPendingPermissionForItsSession() async throws {
        try await verifyCleanup(event: "Stop", closesSecond: true)
    }

    func testPostToolUseClosesOnlyItsMatchingPermission() async throws {
        try await verifyCleanup(event: "PostToolUse", closesSecond: false)
    }

    func testStopFollowedByNewPermissionRequestStillReceivesApprovalResponse() async throws {
        let path = "/tmp/nook-perm-\(UUID().uuidString).sock"
        let server = HookSocketServer(socketPath: path)
        defer { server.stop() }

        let runtime = SessionRuntime(
            lifecycle: .init(
                startIngress: { _ in },
                stopIngress: {},
                setStatusChecksRunning: { _ in }
            ),
            eventSink: { _ in }
        )
        runtime.start()
        defer { runtime.stop() }
        let runtimeOnEvent = runtime.hookCallbacks?.onEvent

        let oldRegistered = expectation(description: "old permission socket retained")
        let stopDelivered = expectation(description: "stop delivered")
        let newRegistered = expectation(description: "new permission socket retained")
        server.start(onEvent: { received in
            runtimeOnEvent?(received)
            if received.event == "PermissionRequest", received.toolUseId == "old-turn" {
                oldRegistered.fulfill()
            } else if received.event == "Stop" {
                stopDelivered.fulfill()
            } else if received.event == "PermissionRequest", received.toolUseId == "new-turn" {
                newRegistered.fulfill()
            }
        })
        let listening = await server.isListeningForTesting()
        XCTAssertTrue(listening)

        let oldClient = try sendHook(event: "PermissionRequest", status: "waiting_for_approval", toolId: "old-turn", to: path)
        defer { close(oldClient) }
        await fulfillment(of: [oldRegistered], timeout: 2)

        // Send Stop immediately followed by the next turn's PermissionRequest.
        let stopClient = try sendHook(event: "Stop", status: "idle", toolId: "old-turn", to: path)
        close(stopClient)
        let newClient = try sendHook(event: "PermissionRequest", status: "waiting_for_approval", toolId: "new-turn", to: path)
        defer { close(newClient) }

        await fulfillment(of: [stopDelivered, newRegistered], timeout: 2)
        // Drain SessionRuntime ingress and MainActor callbacks, then synchronize
        // with the socket server's serial queue before checking pending state.
        await runtime.waitForIngress()
        await Task.yield()
        let stillListening = await server.isListeningForTesting()
        XCTAssertTrue(stillListening)

        let oldClosed = await Task.detached { Self.isClosed(oldClient, timeoutMs: 1000) }.value
        XCTAssertTrue(oldClosed, "Previous turn's permission socket must close on Stop")
        XCTAssertTrue(server.hasPendingPermission(sessionId: "permission-fixture"))

        server.respondToPermission(toolUseId: "new-turn", decision: "allow")
        let responseData = await Task.detached { Self.readAll(newClient, timeoutMs: 1000) }.value
        let response = try JSONDecoder().decode(HookResponse.self, from: responseData)
        XCTAssertEqual(response.decision, "allow", "New turn's permission socket must still receive approval response")
    }

    func testAnswerRouteChangesFireOncePerTransition() async throws {
        let path = "/tmp/nook-route-\(UUID().uuidString).sock"
        let server = HookSocketServer(socketPath: path)
        defer { server.stop() }

        let routes = RouteRecorder()
        let available = expectation(description: "route became available")
        let revoked = expectation(description: "route revoked after reply")
        let registered = expectation(description: "permission request delivered")
        server.start(callbacks: HookSocketCallbacks(
            onEvent: { received in
                if received.event == "PermissionRequest" { registered.fulfill() }
            },
            onAnswerRouteChanged: { sessionId, toolUseId, isAvailable in
                routes.append(sessionId: sessionId, toolUseId: toolUseId, available: isAvailable)
                if isAvailable { available.fulfill() } else { revoked.fulfill() }
            }
        ))
        let listening = await server.isListeningForTesting()
        XCTAssertTrue(listening)

        let client = try sendHook(event: "PermissionRequest", status: "waiting_for_approval", toolId: "route-1", to: path)
        defer { close(client) }
        await fulfillment(of: [registered, available], timeout: 2)

        XCTAssertTrue(server.hasPendingPermission(toolUseId: "route-1"))
        XCTAssertFalse(server.hasPendingPermission(toolUseId: "route-other"))

        server.respondToPermission(toolUseId: "route-1", decision: "allow")
        await fulfillment(of: [revoked], timeout: 2)

        XCTAssertFalse(server.hasPendingPermission(toolUseId: "route-1"))
        XCTAssertEqual(
            routes.snapshot.map(\.available),
            [true, false],
            "Each availability transition must be published exactly once"
        )
    }

    private func verifyCleanup(event: String, closesSecond: Bool) async throws {
        let path = "/tmp/nook-perm-\(UUID().uuidString).sock"
        let server = HookSocketServer(socketPath: path)
        defer { server.stop() }
        let pending = expectation(description: "two permission sockets retained")
        pending.expectedFulfillmentCount = 2
        let finished = expectation(description: "cleanup event delivered")
        server.start(onEvent: { received in
            if received.event == "PermissionRequest" { pending.fulfill() }
            if received.event == event { finished.fulfill() }
        })
        let listening = await server.isListeningForTesting()
        XCTAssertTrue(listening)
        let first = try sendHook(event: "PermissionRequest", status: "waiting_for_approval", toolId: "first", to: path)
        defer { close(first) }
        let second = try sendHook(event: "PermissionRequest", status: "waiting_for_approval", toolId: "second", to: path)
        defer { close(second) }
        await fulfillment(of: [pending], timeout: 2)
        XCTAssertTrue(server.hasPendingPermission(sessionId: "permission-fixture"))

        let notification = try sendHook(event: event, status: "idle", toolId: "first", to: path)
        close(notification)
        await fulfillment(of: [finished], timeout: 2)
        let firstClosed = await Task.detached { Self.isClosed(first, timeoutMs: 1000) }.value
        XCTAssertTrue(firstClosed, "The completed permission connection must close without a user response")
        if closesSecond {
            let secondClosed = await Task.detached { Self.isClosed(second, timeoutMs: 1000) }.value
            XCTAssertTrue(secondClosed)
            XCTAssertFalse(server.hasPendingPermission(sessionId: "permission-fixture"))
        } else {
            XCTAssertFalse(Self.isClosed(second, timeoutMs: 0), "A different pending tool must stay connected")
            XCTAssertTrue(server.hasPendingPermission(sessionId: "permission-fixture"))
        }
    }

    /// Wait for actual socket EOF, with a bounded poll rather than a timing sleep.
    private nonisolated static func isClosed(_ client: Int32, timeoutMs: Int32) -> Bool {
        var descriptor = pollfd(fd: client, events: Int16(POLLIN | POLLHUP), revents: 0)
        guard poll(&descriptor, 1, timeoutMs) > 0 else { return false }
        var byte: UInt8 = 0
        return recv(client, &byte, 1, MSG_DONTWAIT) == 0
    }

    private nonisolated static func readAll(_ client: Int32, timeoutMs: Int32) -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while Date() < deadline {
            let remainingMs = max(1, Int32(deadline.timeIntervalSinceNow * 1000))
            var descriptor = pollfd(fd: client, events: Int16(POLLIN | POLLHUP), revents: 0)
            guard poll(&descriptor, 1, remainingMs) > 0 else { break }
            let count = recv(client, &buffer, buffer.count, MSG_DONTWAIT)
            if count > 0 {
                result.append(contentsOf: buffer[0..<count])
            } else {
                break
            }
        }
        return result
    }

    /// Leave the read half open, exactly as a hook waiting for permission does.
    private func sendHook(event: String, status: String, toolId: String, to path: String) throws -> Int32 {
        let client = socket(AF_UNIX, SOCK_STREAM, 0)
        guard client >= 0 else { throw POSIXError(.EIO) }
        do {
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            path.withCString { source in
                withUnsafeMutablePointer(to: &address.sun_path) { destination in
                    _ = strcpy(UnsafeMutableRawPointer(destination).assumingMemoryBound(to: CChar.self), source)
                }
            }
            let result = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(client, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard result == 0 else { throw POSIXError(.ECONNREFUSED) }
            let payload = try JSONSerialization.data(withJSONObject: [
                "session_id": "permission-fixture", "cwd": "/tmp", "event": event,
                "status": status, "tool": "Bash", "tool_use_id": toolId
            ])
            let written = payload.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
            guard written == payload.count else { throw POSIXError(.EIO) }
            shutdown(client, SHUT_WR)
            return client
        } catch {
            close(client)
            throw error
        }
    }
}

private final class RouteRecorder: @unchecked Sendable {
    struct Event {
        let sessionId: String
        let toolUseId: String
        let available: Bool
    }

    private let lock = NSLock()
    private var events: [Event] = []

    func append(sessionId: String, toolUseId: String, available: Bool) {
        lock.lock()
        events.append(Event(sessionId: sessionId, toolUseId: toolUseId, available: available))
        lock.unlock()
    }

    var snapshot: [Event] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}
