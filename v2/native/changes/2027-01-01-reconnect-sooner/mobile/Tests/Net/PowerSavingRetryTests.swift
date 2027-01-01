import Testing
@testable import HermesHQNative

@Suite struct PowerSavingRetryTests {
    /// The longest wait before each retry while saving power, after the first connection.
    private func longestWait(retry: Int) -> Double {
        let normal = ReconnectBackoff.afterReady.ceiling(attempt: retry - 1)
        return ReconnectBackoff.savesPower(retry: retry) ? ReconnectBackoff.stretched(normal) : normal
    }

    @Test func theFirstFiveRetriesStayQuick() {
        #expect((1...5).map { longestWait(retry: $0) } == [0.3, 0.6, 1.2, 2.4, 4.8])
    }

    @Test func aLongOutageKeepsTheSlowDelays() {
        for retry in 6...40 {
            #expect(longestWait(retry: retry) == 60)
        }
    }

    @Test func slowDelaysStayBetweenOneAndFiveMinutes() {
        #expect(ReconnectBackoff.stretched(0) == 60)
        #expect(ReconnectBackoff.stretched(20) == 80)
        #expect(ReconnectBackoff.stretched(120) == 300)
    }
}
