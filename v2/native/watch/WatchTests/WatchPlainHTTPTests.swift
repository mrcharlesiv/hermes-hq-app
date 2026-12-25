import Foundation
import Testing
@testable import HermesWatch

/// A gateway saved with a plain `http://` name loads on the iPhone for the names App/Info.plist lists; the watch app
/// takes the same list and nothing wider. App Transport Security refuses a load before any connection, so these tell
/// its refusal apart from a name that simply doesn't resolve.
@Suite("Watch plain HTTP gateways") struct WatchPlainHTTPTests {
    private func refusedByTransportSecurity(_ address: String) async -> Bool {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 3
        configuration.waitsForConnectivity = false
        do {
            _ = try await URLSession(configuration: configuration).data(from: URL(string: address)!)
            return false
        } catch {
            return (error as? URLError)?.code == .appTransportSecurityRequiresSecureConnection
        }
    }

    @Test(arguments: ["http://studio.tail1234.ts.net:9119/api/auth/me", "http://studio.home.arpa:9119/",
                      "http://studio.internal:9119/", "http://studio.lan:9119/", "http://studio.local:9119/",
                      "http://studio:9119/", "http://192.168.1.20:9119/", "http://[fd7a:115c:a1e0::1]:9119/"])
    func theIPhonesPrivateNamesLoad(address: String) async {
        #expect(await refusedByTransportSecurity(address) == false)
    }

    /// The bare Tailscale IPv4 range (100.64.0.0/10) is refused with these keys on the iPhone too, so the watch adds
    /// nothing for it.
    @Test(arguments: ["http://hermes.example.com/", "http://studio.ts.net.example.com/", "http://100.101.102.103:9119/"])
    func publicNamesStillNeedHTTPS(address: String) async {
        #expect(await refusedByTransportSecurity(address))
    }

    /// The same keys as the iPhone's, and no `NSAllowsArbitraryLoads`.
    @Test func theExceptionsAreTheIPhones() throws {
        let security = try #require(Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any])
        #expect(Set(security.keys) == ["NSAllowsLocalNetworking", "NSExceptionDomains"])
        #expect(security["NSAllowsLocalNetworking"] as? Bool == true)
        let domains = try #require(security["NSExceptionDomains"] as? [String: [String: Bool]])
        #expect(Set(domains.keys) == ["ts.net", "home.arpa", "internal", "lan"])
        for rule in domains.values {
            #expect(rule == ["NSIncludesSubdomains": true, "NSExceptionAllowsInsecureHTTPLoads": true])
        }
    }
}
