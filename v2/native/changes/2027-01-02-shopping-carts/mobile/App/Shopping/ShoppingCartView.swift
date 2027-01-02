import SwiftUI

struct ShoppingCartView: View {
    let model: ShoppingCartPage
    @State private var budgetText = ""
    @State private var budgetEditor = false
    @State private var removing: ShoppingCart.Line?
    @State private var releasing = false
    @State private var clearing = false
    @State private var replacing: ShoppingCart.Line?
    @State private var review: Checkout?
    @State private var requested: Checkout?
    private struct Checkout: Identifiable {
        let cart: ShoppingCart
        let store: String
        var id: String { store }
    }
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if model.loading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        if let error = model.error {
                            panel {
                                Label(error, systemImage: "exclamationmark.triangle")
                                Button(hqText("Refresh")) { Task { await model.refresh() } }
                            }.id("cart.error")
                        }
                        if let target = model.target, let cart = model.current {
                            detail(cart, target: target)
                        } else if model.target == nil, !model.entries.isEmpty {
                            directory
                        } else if model.error == nil {
                            ContentUnavailableView(hqText("Your cart is empty"), systemImage: "bag",
                                description: Text(hqText("Ask a Bot to find products in a personal chat. Open a product and tap Add to cart.")))
                        }
                    }
                }
                .frame(maxWidth: 640)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: model.error) { _, error in
                if error != nil { reader.scrollTo("cart.error", anchor: .top) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let cart = model.current, dockCheckout(cart), let store = cart.stores.first {
                    VStack(spacing: 0) {
                        Divider()
                        checkout(cart, store: store)
                            .frame(maxWidth: 640)
                            .padding(.horizontal, 20).padding(.vertical, 14)
                    }
                    .frame(maxWidth: .infinity)
                    .background(Color.hqGroupedCard)
                }
            }
        }
        .background(Color.hqGroupedPage)
        .tint(Color.hqTint)
        .disabled(model.saving)
        .refreshable { await model.refresh() }
        .sheet(item: $replacing) { line in
            if let cart = model.current { replacementPicker(line, cart: cart) }
        }
        .sheet(item: $review, onDismiss: {
            guard let checkout = requested else { return }
            requested = nil
            model.prepare(checkout.cart, store: checkout.store)
        }) { checkout in
            checkoutReview(checkout)
        }
        .onChange(of: phase) { _, newValue in
            if newValue == .active { Task { await model.refresh() } }
        }
    }

    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color.hqGroupedCard, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func count(_ lines: [ShoppingCart.Line]) -> String {
        let qty = lines.reduce(0) { $0 + $1.qty }
        return qty == 1 ? hqText("1 item") : String(format: hqText("%@ items"), String(qty))
    }

    @ViewBuilder
    private func bot(_ profile: String) -> some View {
        if let bot = model.context.bots.first(where: { $0.id == profile }) {
            BotAvatar(bot: bot, size: 32, accountId: model.context.account.id).accessibilityHidden(true)
        }
        Text(model.context.botName(profile)).font(.hq(.headline)).foregroundStyle(Color.hqLabel)
    }

    private var directory: some View {
        LazyVStack(spacing: 12) {
            ForEach(model.entries) { entry in
                let cart = entry.cart
                let active = cart.lines.filter { !$0.saved }
                Button { model.open(entry.id) } label: {
                    panel {
                        HStack(spacing: 10) {
                            bot(entry.id.profile)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.bold())
                        }
                        if let pending = cart.pending {
                            Label(hqText("Waiting for review") + " · " + pending.store, systemImage: "clock")
                                .foregroundStyle(Color.hqTintText)
                        }
                        Text(cart.lines.map(\.title).joined(separator: " · ").nonEmptyCartText
                             ?? cart.orders.last?.store ?? hqText("Shopping cart"))
                            .lineLimit(2).foregroundStyle(Color.hqLabel)
                        if !active.isEmpty {
                            LabeledContent(count(active), value: amount(cart)).font(.hq(.headline))
                        } else if !cart.lines.isEmpty {
                            Label(hqText("Saved for later"), systemImage: "bookmark.fill")
                        }
                        Text(Date(timeIntervalSince1970: Double(cart.updated) / 1000), format: .dateTime.month().day().hour().minute())
                            .font(.hq(.caption))
                    }
                    .foregroundStyle(Color.hqLabel2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("carts.open")
            }
        }
    }

    @ViewBuilder
    private func detail(_ cart: ShoppingCart, target: ShoppingCartPage.Target) -> some View {
        let locked = !model.editable || cart.pending != nil
        let stores = cart.stores
        let saved = cart.lines.filter(\.saved)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                bot(target.profile)
                Spacer(minLength: 0)
                if model.saving { ProgressView().controlSize(.small) }
                if !typeSize.isAccessibilitySize { budgetButton(cart).disabled(locked) }
                cartMenu(cart).disabled(locked)
            }
            if typeSize.isAccessibilitySize { budgetButton(cart).disabled(locked) }
            if model.context.readOnly { Text(hqText("This gateway is read-only.")) }
        }
        .padding(.leading, 4)

        if let pending = cart.pending {
            panel {
                Label(hqText("Waiting for review") + " · " + pending.store, systemImage: "clock")
                    .font(.hq(.headline))
                Text(hqText("Check the order in chat. If the Bot cannot prepare it, end the review to edit these items."))
                    .foregroundStyle(Color.hqLabel2).font(.hq(.subheadline))
                Button(hqText("End review"), role: .destructive) { releasing = true }
                    .disabled(!model.editable)
                    .confirmationDialog(hqText("End this review?"), isPresented: $releasing, titleVisibility: .visible) {
                        Button(hqText("End review"), role: .destructive) { model.change(cart, releasing: true) { $0.pending = nil } }
                    } message: {
                        Text(hqText("This unlocks your cart. Cancel any open order card in chat before asking for a new total."))
                    }
            }
        }
        if stores.count > 1 {
            subtotal(cart)
            Text(hqText("Request a separate total for each store.")).font(.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
        }
        ForEach(stores, id: \.self) { store in
            let items = cart.active(store)
            panel {
                groupHeader(store, icon: "storefront", lines: items)
                ForEach(items) { item in
                    Divider()
                    line(item, cart: cart, locked: locked)
                }
                if !dockCheckout(cart) {
                    Divider()
                    checkout(cart, store: store)
                }
            }
        }
        if model.chat == nil {
            VStack(spacing: 8) {
                Button { model.openChat() } label: {
                    Label(hqText("Open chat"), systemImage: "bubble.left").frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("cart.chat")
                if !stores.isEmpty && cart.pending == nil {
                    Text(hqText("In chat, choose ⋯ → View cart to prepare checkout."))
                        .font(.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                }
            }
        }
        if !saved.isEmpty {
            panel {
                groupHeader(hqText("Saved for later"), icon: "bookmark", lines: saved)
                ForEach(saved) { item in
                    Divider()
                    line(item, cart: cart, locked: locked)
                }
            }
        }
        if !cart.orders.isEmpty {
            panel {
                LabeledContent(hqText("Reserved"), value: money(cart.reserved, cart)).font(.hq(.headline))
                Text(hqText("An approval reserves budget. Check the store for confirmation before ordering again."))
                    .font(.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                ForEach(cart.orders.indices.reversed(), id: \.self) { index in
                    let order = cart.orders[index]
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent(order.store, value: money(order.total, cart))
                        Text(hqText("Approval attempted · Check store")).font(.hq(.subheadline).bold())
                        Text(Date(timeIntervalSince1970: Double(order.at) / 1000), format: .dateTime.year().month().day().hour().minute())
                            .font(.hq(.caption)).foregroundStyle(Color.hqLabel2)
                    }
                }
            }
        }
    }

    private func groupHeader(_ title: String, icon: String, lines: [ShoppingCart.Line]) -> some View {
        HStack {
            Label(title, systemImage: icon).font(.hq(.headline)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            Text(count(lines)).font(.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
        }
    }

    private func cartMenu(_ cart: ShoppingCart) -> some View {
        let locked = cart.lines.contains(where: \.locked)
        return Menu {
            Button { Task { await model.refresh() } } label: {
                Label(hqText("Refresh cart"), systemImage: "arrow.clockwise")
            }
            if locked { Text(hqText("Unlock items before clearing this cart.")) }
            Button(role: .destructive) { clearing = true } label: {
                Label(hqText("Clear cart"), systemImage: "trash")
            }.disabled(locked).accessibilityIdentifier("cart.clear")
        } label: {
            Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
        }
        .foregroundStyle(Color.hqLabel)
        .accessibilityLabel(hqText("Cart actions"))
        .accessibilityIdentifier("cart.actions")
        .confirmationDialog(hqText("Clear this cart?"), isPresented: $clearing, titleVisibility: .visible) {
            Button(hqText("Clear cart"), role: .destructive) { model.change(cart) { try $0.clear() } }
        } message: {
            Text(hqText("This removes all items, saved items, budget and approval history for this chat. It does not cancel an order at the store."))
        }
    }

    private func budgetButton(_ cart: ShoppingCart) -> some View {
        Button {
            budgetText = cart.budget.map { String(format: "%.2f", Double($0) / 100) } ?? ""
            budgetEditor = true
        } label: {
            Label(cart.budget == nil ? hqText("Set budget") : hqText("Edit budget"), systemImage: "wallet.bifold")
                .font(.hq(.subheadline).weight(.medium)).foregroundStyle(Color.hqTintText)
                .padding(.horizontal, 12).padding(.vertical, 8).background(Color.hqAccentSoft, in: Capsule())
                .frame(minHeight: 44)
        }
        .accessibilityValue(cart.budget.map { money($0, cart) } ?? cart.currency)
        .accessibilityIdentifier("cart.budget")
        .alert(hqText("Cart budget") + " · " + cart.currency, isPresented: $budgetEditor) {
            TextField(hqText("Amount"), text: $budgetText).keyboardType(.decimalPad)
            Button(hqText("Save")) { model.change(cart) { $0.budget = parsedBudget } }.disabled(parsedBudget == nil)
            if cart.budget != nil {
                Button(hqText("Remove budget"), role: .destructive) { model.change(cart) { $0.budget = nil } }
            }
            Button(hqText("Cancel"), role: .cancel) {}
        } message: {
            Text(hqText("Includes delivery, taxes, fees and previous approvals for this cart."))
        }
    }

    private func amount(_ cart: ShoppingCart, store: String? = nil) -> String {
        cart.subtotal(store).map { money($0, cart) } ?? hqText("Price pending")
    }

    private func subtotal(_ cart: ShoppingCart, store: String? = nil) -> some View {
        LabeledContent {
            Text(amount(cart, store: store)).font(.hq(.title2).bold()).monospacedDigit()
        } label: {
            Text(hqText("Product subtotal") + " · " + cart.currency)
                .font(.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
        }
        .foregroundStyle(Color.hqLabel)
    }

    private func dockCheckout(_ cart: ShoppingCart) -> Bool {
        model.chat != nil && cart.stores.count == 1 && cart.pending == nil &&
            !typeSize.isAccessibilitySize && heightClass != .compact && model.error == nil
    }

    private func checkout(_ cart: ShoppingCart, store: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            subtotal(cart, store: store)
            if cart.exceedsOrderLimit(store) {
                Text(hqText("Save some items for later. Each store can quote up to 20 different items at once."))
                    .foregroundStyle(Color.hqRed)
            } else if cart.overBudget(store) {
                Text(hqText("Over budget. Adjust items or edit the budget.")).foregroundStyle(Color.hqRed)
            }
            if model.chat != nil, cart.pending == nil {
                Button { review = Checkout(cart: cart, store: store) } label: {
                    Text(hqText("Prepare checkout")).font(.hq(.headline)).frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.editable || cart.overBudget(store) || cart.exceedsOrderLimit(store))
                .accessibilityIdentifier("cart.prepare")
                if !cart.overBudget(store) && !cart.exceedsOrderLimit(store) {
                    Text(hqText("Your Bot checks stock and the final total. You approve payment in chat."))
                        .foregroundStyle(Color.hqLabel2).multilineTextAlignment(.center).frame(maxWidth: .infinity)
                }
            }
        }
        .font(.hq(.footnote))
    }

    private func checkoutReview(_ checkout: Checkout) -> some View {
        let cart = checkout.cart
        let store = checkout.store
        let items = cart.active(store)
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    panel {
                        groupHeader(store, icon: "storefront", lines: items)
                        ForEach(items) { item in
                            Divider()
                            CartProductView(model: model, item: item, cart: cart, reviewing: true)
                        }
                        Divider()
                        subtotal(cart, store: store)
                    }
                    if cart.orders.contains(where: { $0.store == store }) {
                        Label(hqText("HQ cannot verify a charge. Check the store before trying again."), systemImage: "exclamationmark.triangle")
                    }
                    Label(hqText("Ask the Bot to check this store and return a fresh total in this chat. Sending this request does not authorize payment."),
                          systemImage: "checkmark.shield")
                        .font(.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    if model.current != cart || model.needsRefresh {
                        Text(model.error ?? hqText("The cart changed. Review it and try again.")).foregroundStyle(Color.hqRed)
                    }
                    Button {
                        requested = checkout
                        review = nil
                    } label: {
                        Text(hqText("Send request")).font(.hq(.headline)).frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.editable || model.current != cart)
                    .accessibilityIdentifier("cart.send-request")
                }
                .frame(maxWidth: 640).padding(16)
            }
            .background(Color.hqGroupedPage)
            .navigationTitle(hqText("Prepare checkout"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(hqText("Cancel")) { review = nil } }
            }
        }
        .tint(Color.hqTint)
    }

    private func replacementPicker(_ item: ShoppingCart.Line, cart: ShoppingCart) -> some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.alternatives, id: \.self) { product in
                        Button {
                            replacing = nil
                            model.replace(item, with: product, in: cart)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(product.title).font(.headline)
                                Text(product.store).foregroundStyle(Color.hqLabel2)
                                if !product.options.isEmpty { Text(ShoppingCards.optionsText(product)) }
                                Text(ShoppingCards.priceText(product) ?? hqText("Price pending")).monospacedDigit()
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text(hqText("Choose a product from this chat. The quantity stays the same.")).textCase(nil)
                }
            }
            .navigationTitle(hqText("Replace item"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(hqText("Cancel")) { replacing = nil }
                }
            }
        }
        .tint(Color.hqTint)
    }

    private func line(_ item: ShoppingCart.Line, cart: ShoppingCart, locked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            CartProductView(model: model, item: item, cart: cart)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                                     : AnyLayout(HStackLayout(spacing: 4))
            layout {
                if item.locked || cart.pending != nil {
                    Label(hqText("Quantity") + " · \(item.qty)", systemImage: "lock.fill")
                        .font(.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                } else {
                    HStack(spacing: 0) {
                        step(item, cart: cart, up: false)
                        Text(String(item.qty)).font(.hq(.headline)).monospacedDigit().frame(minWidth: 24)
                            .accessibilityLabel(hqText("Quantity") + " · \(item.qty)")
                            .accessibilityIdentifier("cart.quantity")
                        step(item, cart: cart, up: true)
                    }
                    .background(Color.hqFill3, in: Capsule())
                    .disabled(locked)
                }
                HStack(spacing: 4) {
                    Spacer(minLength: 0)
                    if !item.locked && cart.pending == nil {
                        Button { update(item, cart: cart) { $0.saved.toggle() } } label: {
                            Group {
                                if item.saved {
                                    Text(hqText("Move to cart")).font(.hq(.subheadline).weight(.medium))
                                        .foregroundStyle(Color.hqTintText)
                                } else {
                                    Image(systemName: "bookmark")
                                }
                            }
                                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel(item.saved ? hqText("Move to cart") : hqText("Save for later"))
                        .accessibilityHint(item.title)
                        .accessibilityIdentifier("cart.save")
                        .disabled(locked)
                    }
                    itemMenu(item, cart: cart, locked: locked)
                }
            }
            .foregroundStyle(Color.hqLabel)
            .buttonStyle(.borderless)
        }
    }

    private func step(_ item: ShoppingCart.Line, cart: ShoppingCart, up: Bool) -> some View {
        Button { update(item, cart: cart) { $0.qty += up ? 1 : -1 } } label: {
            Image(systemName: up ? "plus" : "minus").font(.hq(.body).weight(.medium))
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .disabled(up ? item.qty >= 99 : item.qty <= 1)
        .accessibilityLabel(String(format: up ? hqText("Increase quantity of %@") : hqText("Decrease quantity of %@"), item.title))
        .accessibilityIdentifier(up ? "cart.increase" : "cart.decrease")
    }

    private func itemMenu(_ item: ShoppingCart.Line, cart: ShoppingCart, locked: Bool) -> some View {
        Menu {
            if let url = URL(string: item.url), ShoppingCart.productURL(url) == item.url {
                Button {
                    if let host = model.controller { LinkOpener.open(url, from: host) }
                } label: {
                    Label(hqText("Open") + " " + LinkPreviewParsing.displayHost(url), systemImage: "safari")
                }
            }
            if !locked {
                if !item.locked, !item.saved, !model.alternatives.isEmpty {
                    Button { replacing = item } label: {
                        Label(hqText("Replace item"), systemImage: "arrow.triangle.2.circlepath")
                    }.accessibilityIdentifier("cart.replace")
                }
                Button { update(item, cart: cart) { $0.locked.toggle() } } label: {
                    Label(item.locked ? hqText("Unlock") : hqText("Lock"), systemImage: item.locked ? "lock.open" : "lock")
                }.accessibilityIdentifier("cart.lock")
                if !item.locked {
                    Button(role: .destructive) { removing = item } label: {
                        Label(hqText("Remove"), systemImage: "trash")
                    }.accessibilityIdentifier("cart.remove")
                }
            }
        } label: {
            Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(String(format: hqText("Actions for %@"), item.title))
        .accessibilityIdentifier("cart.item-actions")
        .confirmationDialog(item.title, isPresented: Binding(get: { removing == item }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button(hqText("Remove"), role: .destructive) {
                model.change(cart) { $0.lines.removeAll { $0.id == item.id } }
            }
        }
    }

    private func update(_ item: ShoppingCart.Line, cart: ShoppingCart, change: (inout ShoppingCart.Line) -> Void) {
        model.change(cart) { value in
            if let index = value.lines.firstIndex(of: item) { change(&value.lines[index]) }
        }
    }

    private var parsedBudget: Int? {
        let text = budgetText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard text.range(of: #"^[0-9]{1,12}(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil,
              let amount = Double(text), let cents = ShoppingCart.cents(amount), cents > 0,
              cents >= (model.current?.reserved ?? 0) else { return nil }
        return cents
    }

    private func money(_ value: Int, _ cart: ShoppingCart) -> String {
        ShoppingCards.price(Double(value) / 100, currency: cart.currency)
    }
}

private extension String {
    var nonEmptyCartText: String? { isEmpty ? nil : self }
}
