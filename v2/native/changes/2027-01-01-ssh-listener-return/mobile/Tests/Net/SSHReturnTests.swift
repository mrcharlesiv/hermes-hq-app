import Foundation
import Testing
@testable import HermesHQNative

/// Coming back to the app with a gateway over SSH: iOS may have closed the listener's socket while it was suspended.
@Suite("SSH: the listener after a return", .serialized)
struct SSHReturnTests {
    private struct Bench {
        let ssh = SSHStandIn()
        let hermes: LoopbackHTTP
        let tunnels = SSHTunnels(observesForeground: false)
        let tunnel: SSHTunnel

        init() async throws {
            hermes = try LoopbackHTTP { _ in (200, Data("{}".utf8)) }
            let remote = Int(try await hermes.start())
            let key = SSHKey.generate()
            ssh.authorize(try #require(SSHKey.publicLine(privateKey: key)))
            tunnel = SSHTunnel(host: "127.0.0.1", port: try ssh.start(), user: "tester", remotePort: remote, localPort: 19131,
                               privateKey: key, hostKey: ssh.hostKey)
            tunnels.sync([tunnel])
        }

        var request: URLRequest {
            get throws { URLRequest(url: try #require(URL(string: tunnel.address + "/api/status")), timeoutInterval: 5) }
        }

        /// Each with its own sessions, so none goes out on a connection an earlier one left open.
        func status(_ request: URLRequest) async throws -> Int {
            let transport = HTTPTransport(cookies: false, sshRoute: SSHTunnelRoute(tunnels: tunnels, savedLocalPort: tunnel.localPort))
            defer { transport.invalidate() }
            return try await transport.data(for: request, pool: .bulk, ceiling: 1 << 20).1.statusCode
        }

        func end() {
            tunnels.stopAll()
            ssh.stop()
            hermes.stop()
        }
    }

    /// Takes the socket listening on `port` away from under its channel, which is not told: another socket, listening on
    /// nothing, gets its descriptor. The listener is the one on that port with no peer (Darwin can't be asked whether a
    /// socket listens).
    private static func takeSocket(listeningOn port: Int) -> Bool {
        var taken = false
        for fd in Int32(0)..<4096 {
            var address = sockaddr_in()
            func named(_ ask: (Int32, UnsafeMutablePointer<sockaddr>, UnsafeMutablePointer<socklen_t>) -> Int32) -> Bool {
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                return withUnsafeMutablePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { ask(fd, $0, &length) == 0 }
                }
            }
            guard named({ getsockname($0, $1, $2) }), address.sin_family == sa_family_t(AF_INET),
                  address.sin_port == in_port_t(port).bigEndian, !named({ getpeername($0, $1, $2) }) else { continue }
            let other = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(other) }
            if other >= 0, dup2(other, fd) == fd { taken = true }
        }
        return taken
    }

    @Test func aListenerThatOnlyLooksAliveIsReplaced() async throws {
        let bench = try await Bench()
        defer { bench.end() }
        #expect(try await bench.status(bench.request) == 200)
        let dead = try #require(bench.tunnels.boundPort(forSavedPort: bench.tunnel.localPort))
        try #require(Self.takeSocket(listeningOn: dead))
        // The link still hands out the dead port, and requests to it are refused.
        #expect(bench.tunnels.boundPort(forSavedPort: bench.tunnel.localPort) == dead)
        await #expect(throws: URLError.self) { _ = try await bench.status(bench.request) }

        bench.tunnels.returned()
        #expect(try await bench.status(bench.request) == 200)
        bench.tunnels.returned()
        #expect(try await bench.status(bench.request) == 200)
    }

    @Test func aRequestMadeWhileItReopensWaits() async throws {
        let bench = try await Bench()
        defer { bench.end() }
        // Addressed to the port before the return, as a request already on its way is.
        let early = try bench.tunnels.authorizeRequest(bench.request, forSavedPort: bench.tunnel.localPort)
        // The tunnels' one thread is busy, so the new listener can't be there yet when these ask for it.
        SSHLoop.loop.execute { Thread.sleep(forTimeInterval: 0.5) }
        bench.tunnels.returned()
        #expect(bench.tunnels.isOwned(savedLocalPort: bench.tunnel.localPort))
        #expect(try await bench.status(early) == 200)
        #expect(try await bench.status(bench.request) == 200)
    }
}
