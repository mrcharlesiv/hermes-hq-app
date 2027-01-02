import UIKit

extension ChatViewController {
    var shoppingTarget: ShoppingCartPage.Target? {
        guard let live = session as? LiveChatSession, !live.account.isOpenClaw, !live.usesLinkedDraft,
              roomChrome == nil, lead == nil, !live.chatGone, !live.menus.isThread,
              !live.startsNew || live.listsWhenStarted || live.isBotChat,
              let sid = live.readSessionId, !sid.isEmpty, !sid.hasPrefix("cron_"),
              live.sessionSource != CronInboxAPI.sessionSource,
              !ChatSource.isMessaging(ChatSource.id(live.sessionSource)),
              !["kanban", "oneshot"].contains(ChatSource.id(live.sessionSource))
        else { return nil }
        return .init(profile: live.profile.isEmpty ? "default" : live.profile, sid: sid)
    }

    private var cartContext: MorePages.Context? {
        guard let live = session as? LiveChatSession, let context = MorePages.context,
              live.account.id == context.account.id, !context.account.isOpenClaw else { return nil }
        return context
    }

    var canShowShoppingCart: Bool {
        guard let target = shoppingTarget, let context = cartContext else { return false }
        return context.shoppingProfile(target.profile)
    }

    var canAddShoppingProduct: Bool {
        canShowShoppingCart && cartContext?.shoppingConnected == true && !gatewayLocked
            && composer.viewOnlyReason == nil && (session as? LiveChatSession)?.connection == .ready
    }

    func cartMenuAction() -> UIAction? {
        guard offersCartAction, let target = shoppingTarget else { return nil }
        let item = UIAction(title: hqText("View cart")) { [weak self] _ in
            guard let self, self.offersCartAction, self.shoppingTarget == target else { return }
            self.showShoppingCart()
        }
        item.accessibilityIdentifier = "chat.more.cart"
        return item
    }

    func showShoppingCart(product: ShoppingCards.Product? = nil) {
        guard presentedViewController == nil, let context = cartContext, let target = shoppingTarget else {
            showLongNotice(ShoppingCart.Failure.message(ShoppingCart.Failure.unavailable))
            return
        }
        let page = ShoppingCartPage(context, target: target, chat: self, adding: product).makeController()
        present(ChatSheet.wrap(page, title: hqText("Shopping cart"), detents: [.large()]), animated: true)
    }

    private func readyForCart(_ target: ShoppingCartPage.Target) -> Bool {
        guard let live = session as? LiveChatSession else { return false }
        return target == shoppingTarget && canAddShoppingProduct && cartContext?.canWrite == true
            && !live.isRunning && live.connection == .ready && live.queuedMessages.isEmpty && !composer.sendsToQueue
    }

    func canPrepareShoppingCart(_ target: ShoppingCartPage.Target) -> Bool {
        readyForCart(target) && !checkingShoppingOrder &&
            !ShoppingCards.answers(session.messages, queued: shoppingQueuedTexts).orderStates.values.contains(.waiting)
    }

    private func shoppingCall(_ card: OrderCardRow) -> ToolCall? {
        guard let message = session.messages.last(where: { $0.id == card.messageId && $0.role == .assistant }),
              !message.isStreaming, !message.interrupted, message.error == nil else { return nil }
        for case .tool(let call) in message.parts where card.rowId == "\(message.id)|order\(call.id)" {
            if call.state == .done, ShoppingCards.order(call) == card.order { return call }
        }
        return nil
    }

    /// Read current state even on a different device or after a cold launch. Only a matching, still-pending review
    /// can authorize an order from a cart. Legacy non-cart orders keep their own review and quantity editor.
    func checkShoppingOrder(_ card: OrderCardRow, editing: Bool, deliver: @escaping @MainActor () -> Bool) {
        typealias Failure = ShoppingCart.Failure
        guard !checkingShoppingOrder else { return }
        guard let live = session as? LiveChatSession, !live.account.isOpenClaw else { _ = deliver(); return }
        guard let call = shoppingCall(card) else { showLongNotice(Failure.message(Failure.changedOrder)); return }
        let marker: Int?
        do { marker = try ShoppingCart.marker(before: call.id, messageID: card.messageId, in: session.messages) }
        catch { showLongNotice(Failure.message(error)); return }
        guard let target = shoppingTarget, cartContext?.supportsShoppingCarts == true else {
            if marker == nil { _ = deliver() } else { showLongNotice(Failure.message(Failure.unavailable)) }
            return
        }
        guard let context = cartContext, readyForCart(target) else {
            showLongNotice(Failure.message(Failure.unavailable))
            return
        }

        checkingShoppingOrder = true
        showNotice(hqText("Checking order…"), duration: nil, spinner: true)
        Task {
            defer { checkingShoppingOrder = false }
            var claiming = false
            do {
                let rows = try await ShoppingCartSync.read(context.client)
                guard readyForCart(target), orderStillWaits(card), shoppingCall(card) == call,
                      context.shoppingConnected, session === live, viewIfLoaded?.window != nil else { throw Failure.unavailable }
                let legacy = rows.first { $0["name"]?.string == target.profile }
                if marker == nil, let legacy, legacy["ui_meta"]?[ShoppingCartSync.key] == nil,
                   legacy["ui_meta_revisions"] == nil {
                    hideNotice()
                    _ = deliver()
                    return
                }
                let snapshot = try ShoppingCartSync.snapshot(rows, profile: target.profile)
                if marker == nil, snapshot.cart(target.sid)?.pending == nil {
                    hideNotice()
                    _ = deliver()
                    return
                }
                guard !editing else {
                    showLongNotice(hqText("Cancel this review and edit quantities in the cart."))
                    return
                }
                guard let marker, var cart = snapshot.cart(target.sid), ShoppingCart.exact(call, order: card.order),
                      try ShoppingCart.marker(before: call.id, messageID: card.messageId, in: session.messages) == marker
                else { throw Failure.changedOrder }
                let expires = try await ShoppingCartReceipt.verify(client: live.client, profile: target.profile, sid: target.sid,
                                                                  call: call, order: card.order)
                guard readyForCart(target), context.shoppingConnected, session === live, viewIfLoaded?.window != nil,
                      orderStillWaits(card), shoppingCall(card) == call, expires > Date(),
                      try ShoppingCart.marker(before: call.id, messageID: card.messageId, in: session.messages) == marker
                else { throw Failure.changedOrder }
                try cart.reserve(card.order, marker: marker, at: ShoppingCart.now)
                let changed = try snapshot.edit(cart, at: ShoppingCart.now)
                claiming = true
                _ = try await changed.save(context.client)
                guard readyForCart(target), context.shoppingConnected, session === live, viewIfLoaded?.window != nil,
                      orderStillWaits(card), shoppingCall(card) == call, expires > Date(), deliver() else { throw Failure.uncertain }
                hideNotice()
            } catch {
                showLongNotice(Failure.message(claiming ? Failure.uncertain : error))
            }
        }
    }

    /// Cancelling never requires cart access. Clear only the review for this exact request.
    func releaseShoppingOrder(_ card: OrderCardRow) {
        guard let target = shoppingTarget, let context = cartContext, let call = shoppingCall(card),
              let marker = try? ShoppingCart.marker(before: call.id, messageID: card.messageId, in: session.messages)
        else { return }
        Task {
            do {
                let rows = try await ShoppingCartSync.read(context.client)
                let snapshot = try ShoppingCartSync.snapshot(rows, profile: target.profile)
                guard var cart = snapshot.cart(target.sid), cart.pending?.at == marker,
                      context.shoppingConnected, context.canWrite, shoppingTarget == target else { return }
                cart.pending = nil
                _ = try await snapshot.edit(cart, at: ShoppingCart.now).save(context.client)
            } catch { showLongNotice(ShoppingCart.Failure.message(error)) }
        }
    }
}
