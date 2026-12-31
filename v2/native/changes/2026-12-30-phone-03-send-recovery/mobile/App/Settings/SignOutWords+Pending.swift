import Foundation

extension SignOutWords {
    static func pending(accountId: String, shares: ShareStore?, lost: LostSends) -> (unsent: Int, recordings: Int) {
        // The extension may still hold the lease. Count the request without taking it over.
        var waiting = Set<String>()
        for file in shares?.deliveryFiles(account: accountId) ?? [] {
            guard let data = try? Data(contentsOf: file), let record = try? JSONDecoder().decode(ShareDelivery.self, from: data),
                  record.account == accountId, let params = try? JSONDecoder().decode(JSONValue.self, from: record.params),
                  let input = params["submission_id"]?.nonEmptyString, !lost.contains(accountId: accountId, submission: input) else { continue }
            waiting.insert(input)
        }
        let unsent = QueueStash.shared.count(accountId: accountId) + lost.count(accountId: accountId) + waiting.count
        let memos = MemoAccountStores.shared
        let recordings = memos.accountId == accountId ? (memos.drafts?.paths.count ?? 0) : MemoDraftStore.savedCount(accountId: accountId)
        return (unsent, recordings)
    }
}
