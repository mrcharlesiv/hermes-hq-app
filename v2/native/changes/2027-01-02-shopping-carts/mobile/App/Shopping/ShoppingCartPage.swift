import Observation
import SwiftUI
import UIKit

extension ShoppingCart.Failure {
    @MainActor static func message(_ error: Error) -> String {
        switch error as? Self {
        case .conflict: hqText("The cart changed on another device. Refresh and review it before trying again.")
        case .unsupported: hqText("Update HQ and the Hermes gateway to use synced carts.")
        case .limit: hqText("Cart limit reached. Remove an item or start a new chat.")
        case .invalid: hqText("These cart details could not be verified. Check the product link, options and price.")
        case .differentCurrency: hqText("Use a separate chat for a different currency.")
        case .pendingReview: hqText("Finish or cancel the current review before changing the cart.")
        case .changedOrder: hqText("The order no longer matches this cart. Cancel it and request a new total.")
        case .budget: hqText("This exceeds your remaining budget. Check the quantities and any previous approvals.")
        case .estimated: hqText("A budget requires a final total. Ask for a new order without an estimate.")
        case .uncertain: hqText("Delivery is uncertain. Check the chat and store before taking any further action.")
        default: hqText("Couldn’t verify this cart. Check the connection and refresh.")
        }
    }
}

extension MorePages.Context {
    var supportsShoppingCarts: Bool {
        !account.isOpenClaw && !account.locallyReadOnly && !readOnly
    }

    func shoppingProfile(_ name: String) -> Bool {
        supportsShoppingCarts && bots.contains { $0.id == name && !$0.hidden }
    }

    var shoppingConnected: Bool {
        supportsShoppingCarts && services.account?.id == account.id && pages.gateway === client
            && MorePages.context?.client === client && isOnline
    }
}

@MainActor @Observable
final class ShoppingCartPage {
    typealias Failure = ShoppingCart.Failure

    struct Target: Hashable {
        let profile, sid: String
    }
    struct Entry: Identifiable {
        let id: Target
        let cart: ShoppingCart
    }

    let context: MorePages.Context
    let target: Target?
    let products: [ShoppingCards.Product]
    @ObservationIgnored weak var chat: ChatViewController?
    @ObservationIgnored weak var controller: UIViewController?
    @ObservationIgnored private var product: ShoppingCards.Product?
    private var snapshots: [String: ShoppingCartSync] = [:] {
        didSet {
            guard let cart = current else { alternatives = []; return }
            alternatives = products.filter { product in
                guard product.currency == cart.currency, let url = ShoppingCart.productURL(product.url) else { return false }
                let options = product.options.map(ShoppingCart.Option.init)
                return !cart.lines.contains {
                    $0.store == product.store && $0.url == url && $0.sameOptions(options)
                }
            }
        }
    }
    private(set) var alternatives: [ShoppingCards.Product] = []
    var loading = true
    var saving = false
    var error: String?
    var needsRefresh = false
    private var reading = false

    init(_ context: MorePages.Context, target: Target? = nil, chat: ChatViewController? = nil, adding: ShoppingCards.Product? = nil) {
        self.context = context
        self.target = target
        self.chat = chat
        self.products = chat.map { ShoppingCart.catalog($0.session.messages) } ?? []
        product = adding
    }

    func makeController() -> UIViewController {
        let title = target == nil ? hqText("Carts") : hqText("Shopping cart")
        let page = MorePageController(title: title, identifier: target == nil ? "carts" : "cart", ShoppingCartView(model: self))
        controller = page
        page.keyRefresh = { [weak self] in Task { await self?.refresh() } }
        page.onAppear = page.keyRefresh
        return page
    }

    var entries: [Entry] {
        snapshots.values.flatMap { snapshot in
            snapshot.carts.map { Entry(id: Target(profile: snapshot.profile, sid: $0.sid), cart: $0) }
        }.sorted { $0.cart.updated > $1.cart.updated }
    }

    var current: ShoppingCart? {
        guard let target else { return nil }
        return snapshots[target.profile]?.cart(target.sid)
    }

    var editable: Bool { !needsRefresh && !loading && !saving && context.canWrite && context.shoppingConnected }

    func open(_ target: Target) {
        guard context.shoppingConnected else { error = Failure.message(Failure.unavailable); return }
        let page = ShoppingCartPage(context, target: target).makeController()
        controller?.navigationController?.pushViewController(page, animated: true)
    }

    func openChat() {
        guard let target, context.shoppingConnected else { error = Failure.message(Failure.unavailable); return }
        guard let navigation = controller?.navigationController, context.shoppingProfile(target.profile) else { return }
        MorePages.openChat(sessionId: target.sid, profile: target.profile, title: context.botName(target.profile), on: navigation)
        (navigation.topViewController as? ChatViewController)?.openedFromCart = true
    }

    func refresh() async {
        guard !reading, !saving else { return }
        reading = true
        defer { reading = false; loading = false }
        error = nil
        needsRefresh = false
        let adding = product
        product = nil // A refresh must never re-add a removed product or retry a failed write.
        do {
            guard context.shoppingConnected else { throw Failure.unavailable }
            let rows = try await ShoppingCartSync.read(context.client)
            guard context.shoppingConnected else { throw Failure.unavailable }
            if let target {
                guard context.shoppingProfile(target.profile) else { throw Failure.unavailable }
                let snapshot = try ShoppingCartSync.snapshot(rows, profile: target.profile)
                snapshots = [target.profile: snapshot]
                if let adding {
                    guard let chat, context.canWrite, chat.shoppingTarget == target, chat.canAddShoppingProduct,
                          ShoppingCart.catalog(chat.session.messages).contains(adding) else { throw Failure.unavailable }
                    var cart = snapshot.cart(target.sid) ?? ShoppingCart(sid: target.sid, updated: ShoppingCart.now, currency: adding.currency)
                    try cart.add(adding)
                    if cart != current { try await save(cart) }
                }
            } else {
                var loaded: [String: ShoppingCartSync] = [:]
                for name in Set(rows.compactMap({ $0["name"]?.nonEmptyString })) where context.shoppingProfile(name) {
                    do { loaded[name] = try ShoppingCartSync.snapshot(rows, profile: name) }
                    catch { self.error = Failure.message(error) }
                }
                snapshots = loaded
                if loaded.isEmpty { throw Failure.unsupported }
            }
        } catch {
            if !context.shoppingConnected { snapshots.removeAll() }
            self.error = Failure.message(error)
            needsRefresh = true
        }
    }

    private func save(_ cart: ShoppingCart) async throws {
        guard let target, let snapshot = snapshots[target.profile], cart.sid == target.sid,
              context.shoppingProfile(target.profile), context.canWrite, context.shoppingConnected else { throw Failure.unavailable }
        let update = try snapshot.edit(cart, at: ShoppingCart.now)
        let saved = try await update.save(context.client)
        guard context.shoppingConnected else { throw Failure.uncertain }
        snapshots[target.profile] = saved
    }

    /// Work against the cart actually rendered, avoiding a delayed tap mutating a newer value.
    func change(_ shown: ShoppingCart, releasing: Bool = false, _ edit: (inout ShoppingCart) throws -> Void) {
        guard editable, !reading, shown == current, shown.pending == nil || releasing else { return }
        var next = shown
        do { try edit(&next); try next.validate() }
        catch { self.error = Failure.message(error); return }
        guard next != shown else { return }
        persist(next)
    }

    func replace(_ line: ShoppingCart.Line, with product: ShoppingCards.Product, in shown: ShoppingCart) {
        guard let target, let chat, chat.shoppingTarget == target, chat.canAddShoppingProduct,
              ShoppingCart.catalog(chat.session.messages).contains(product) else {
            error = Failure.message(Failure.changedOrder)
            return
        }
        change(shown) { try $0.add(product, replacing: line.id) }
    }

    func prepare(_ shown: ShoppingCart, store: String) {
        guard editable, !reading, shown == current, let target, let chat,
              chat.canPrepareShoppingCart(target) else { error = hqText("Wait for the current reply or order review to finish."); return }
        var next = shown
        do {
            let text = try next.prepare(store: store, at: ShoppingCart.now)
            persist(next, request: text)
        } catch { self.error = Failure.message(error) }
    }

    private func persist(_ next: ShoppingCart, request: String? = nil) {
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await save(next)
                if let request {
                    guard let target, let chat, let controller, controller.viewIfLoaded?.window != nil,
                          chat.canPrepareShoppingCart(target), chat.sendFromCard(request, display: request)
                    else { throw Failure.uncertain }
                    controller.dismiss(animated: true)
                }
                Haptics.play(.selection)
            } catch {
                self.error = Failure.message(error)
                needsRefresh = true
            }
        }
    }
}
