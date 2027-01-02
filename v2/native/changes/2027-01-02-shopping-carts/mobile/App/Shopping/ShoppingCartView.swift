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

    var body: some View {
        List {
            if model.loading {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                if let error = model.error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Color.hqLabel)
                        Button(hqText("Refresh")) { Task { await model.refresh() } }
                    }
                }
                if let target = model.target, let cart = model.current {
                    detail(cart, target: target)
                } else if model.target == nil, !model.entries.isEmpty {
                    directory
                } else if model.error == nil {
                    ContentUnavailableView(hqText("Your cart is empty"), systemImage: "cart",
                        description: Text(hqText("Ask a Bot to find products in a personal chat. Open a product and tap Add to cart.")))
                }
            }
        }
        .listStyle(.insetGrouped)
        .tint(Color.hqTint)
        .disabled(model.saving)
        .overlay(alignment: .top) {
            if model.saving { ProgressView().padding(12).background(.regularMaterial, in: Capsule()) }
        }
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

    private var directory: some View {
        ForEach(model.entries) { entry in
            Button { model.open(entry.id) } label: {
                HStack(spacing: 12) {
                    Image(systemName: entry.cart.pending == nil ? "cart.fill" : "clock").foregroundStyle(Color.hqTint)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.context.botName(entry.id.profile)).font(.headline)
                        Text(entry.cart.lines.map(\.title).joined(separator: " · ").nonEmptyCartText
                            ?? entry.cart.orders.last?.store ?? hqText("Shopping cart"))
                            .lineLimit(2).foregroundStyle(Color.hqLabel2)
                        Text(Date(timeIntervalSince1970: Double(entry.cart.updated) / 1000), format: .dateTime.month().day().hour().minute())
                            .font(.caption).foregroundStyle(Color.hqLabel2)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Color.hqLabel2)
                }
                .foregroundStyle(Color.hqLabel)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("carts.open")
        }
    }

    @ViewBuilder
    private func detail(_ cart: ShoppingCart, target: ShoppingCartPage.Target) -> some View {
        let locked = !model.editable || cart.pending != nil
        Section {
            LabeledContent(hqText("Bot"), value: model.context.botName(target.profile))
            if model.chat == nil {
                Button { model.openChat() } label: { Label(hqText("Open chat"), systemImage: "bubble.left") }
                    .accessibilityIdentifier("cart.chat")
            }
            if let pending = cart.pending {
                Label(hqText("Waiting for review") + " · " + pending.store, systemImage: "clock")
                Text(hqText("Check the order in chat. If the Bot cannot prepare it, end the review to edit these items."))
                    .foregroundStyle(Color.hqLabel2).font(.subheadline)
                Button(hqText("End review"), role: .destructive) { releasing = true }
                    .disabled(!model.editable)
                    .confirmationDialog(hqText("End this review?"), isPresented: $releasing, titleVisibility: .visible) {
                        Button(hqText("End review"), role: .destructive) { model.change(cart, releasing: true) { $0.pending = nil } }
                    } message: {
                        Text(hqText("This unlocks your cart. Cancel any open order card in chat before asking for a new total."))
                    }
            }
        }

        Section {
            Button {
                budgetText = cart.budget.map { String(format: "%.2f", Double($0) / 100) } ?? ""
                budgetEditor = true
            } label: {
                LabeledContent(hqText("Budget") + " · " + cart.currency,
                               value: cart.budget.map { money($0, cart) } ?? hqText("Set budget"))
            }
            .accessibilityIdentifier("cart.budget")
            .disabled(locked)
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
            if !cart.orders.isEmpty { LabeledContent(hqText("Reserved"), value: money(cart.reserved, cart)) }
            if let budget = cart.budget {
                let remaining = max(0, budget - cart.reserved)
                LabeledContent(hqText("Remaining budget"), value: money(remaining, cart))
                if let subtotal = cart.subtotal(), !cart.stores.isEmpty {
                    ProgressView(value: min(Double(cart.reserved + subtotal) / Double(budget), 1))
                        .accessibilityLabel(hqText("Orders and items against budget"))
                    if subtotal <= remaining {
                        LabeledContent(hqText("Estimated balance after items"), value: money(remaining - subtotal, cart))
                    } else {
                        Label(hqText("Check the remaining budget before checkout."), systemImage: "exclamationmark.triangle")
                    }
                }
            }
        } footer: {
            if model.context.readOnly { Text(hqText("This gateway is read-only.")) }
            else if model.chat == nil { Text(hqText("Open chat and tap the cart to prepare checkout with this Bot.")) }
        }

        ForEach(cart.stores, id: \.self) { store in
            Section {
                ForEach(cart.active(store)) { item in line(item, cart: cart).disabled(locked) }
                LabeledContent(hqText("Product subtotal"), value: cart.subtotal(store).map { money($0, cart) } ?? hqText("Price pending"))
                    .font(.headline)
                if model.chat != nil, cart.pending == nil {
                    Button { review = Checkout(cart: cart, store: store) } label: {
                        Label(hqText("Prepare checkout"), systemImage: "cart").frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(locked || cart.overBudget(store) || cart.exceedsOrderLimit(store))
                    .accessibilityIdentifier("cart.prepare")
                }
            } header: { Text(store).textCase(nil) } footer: {
                if cart.exceedsOrderLimit(store) {
                    Text(hqText("Save some items for later. Each store can quote up to 20 different items at once."))
                } else if cart.overBudget(store) {
                    Text(hqText("This store exceeds the remaining budget."))
                } else if model.chat != nil, cart.pending == nil {
                    Text(hqText("Your Bot will check stock and request a final total for this store. Review the order in chat before you pay."))
                }
            }
        }

        let saved = cart.lines.filter(\.saved)
        if !saved.isEmpty {
            Section(hqText("Saved for later")) {
                ForEach(saved) { item in line(item, cart: cart).disabled(locked) }
            }
        }
        if !cart.orders.isEmpty {
            Section {
                ForEach(cart.orders.indices.reversed(), id: \.self) { index in
                    let order = cart.orders[index]
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent(order.store, value: money(order.total, cart))
                        Text(hqText("Approval attempted · Check store"))
                            .font(.subheadline.bold())
                        Text(Date(timeIntervalSince1970: Double(order.at) / 1000), format: .dateTime.year().month().day().hour().minute())
                            .font(.caption).foregroundStyle(Color.hqLabel2)
                    }
                }
            } header: { Text(hqText("Orders")) } footer: {
                Text(hqText("An approval reserves budget. Check the store for confirmation before ordering again."))
            }
        }
        Section {
            Button(hqText("Clear cart"), role: .destructive) { clearing = true }
                .disabled(locked || cart.lines.contains(where: \.locked))
                .accessibilityIdentifier("cart.clear")
                .confirmationDialog(hqText("Clear this cart?"), isPresented: $clearing, titleVisibility: .visible) {
                    Button(hqText("Clear cart"), role: .destructive) { model.change(cart) { try $0.clear() } }
                } message: {
                    Text(hqText("This removes all items, saved items, budget and approval history for this chat. It does not cancel an order at the store."))
                }
        } footer: {
            if cart.lines.contains(where: \.locked) { Text(hqText("Unlock items before clearing this cart.")) }
        }
    }

    private func checkoutReview(_ checkout: Checkout) -> some View {
        let cart = checkout.cart
        let store = checkout.store
        return NavigationStack {
            List {
                Section {
                    ForEach(cart.active(store)) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(item.qty) × \(item.title)").font(.headline)
                            if !item.options.isEmpty {
                                Text(item.options.map { $0.name + " · " + $0.value }.joined(separator: ", "))
                            }
                        }
                    }
                    LabeledContent(hqText("Product subtotal"), value: cart.subtotal(store).map { money($0, cart) } ?? hqText("Price pending"))
                    if let budget = cart.budget {
                        LabeledContent(hqText("Remaining budget"), value: money(max(0, budget - cart.reserved), cart))
                    }
                } header: { Text(store).textCase(nil) }
                Section {
                    if cart.orders.contains(where: { $0.store == store }) {
                        Label(hqText("HQ cannot verify a charge. Check the store before trying again."), systemImage: "exclamationmark.triangle")
                    }
                    Text(hqText("Ask the Bot to check this store and return a fresh total in this chat. Sending this request does not authorize payment."))
                    Button(hqText("Send request")) {
                        requested = checkout
                        review = nil
                    }
                    .disabled(!model.editable || model.current != cart)
                    .accessibilityIdentifier("cart.send-request")
                }
            }
            .navigationTitle(hqText("Prepare checkout"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(hqText("Cancel")) { review = nil } }
            }
        }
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

    private func line(_ item: ShoppingCart.Line, cart: ShoppingCart) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.title).font(.headline)
            if item.saved { Text(item.store).font(.subheadline).foregroundStyle(Color.hqLabel2) }
            if !item.options.isEmpty {
                Text(item.options.map { $0.name + " · " + $0.value }.joined(separator: ", "))
                    .font(.subheadline).foregroundStyle(Color.hqLabel2)
            }
            Text(item.price.map { money($0, cart) } ?? hqText("Price pending")).monospacedDigit()
            if !item.locked {
                Stepper(value: Binding(get: { item.qty }, set: { value in
                    update(item, cart: cart) { $0.qty = value }
                }), in: 1...99) { Text(hqText("Quantity") + " · \(item.qty)") }
                .accessibilityIdentifier("cart.quantity")
            } else {
                Label(hqText("Quantity") + " · \(item.qty)", systemImage: "lock.fill")
            }
            if !item.locked, !item.saved, !model.alternatives.isEmpty {
                Button(hqText("Replace item")) { replacing = item }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("cart.replace")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { actions(item, cart: cart) }
                VStack(alignment: .leading) { actions(item, cart: cart) }
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func actions(_ item: ShoppingCart.Line, cart: ShoppingCart) -> some View {
        Button(item.locked ? hqText("Unlock") : hqText("Lock")) { update(item, cart: cart) { $0.locked.toggle() } }
            .accessibilityIdentifier("cart.lock")
        if !item.locked {
            Button(item.saved ? hqText("Move to cart") : hqText("Save for later")) { update(item, cart: cart) { $0.saved.toggle() } }
                .accessibilityIdentifier("cart.save")
            Button(hqText("Remove"), role: .destructive) { removing = item }
                .accessibilityIdentifier("cart.remove")
                .confirmationDialog(item.title, isPresented: Binding(get: { removing?.id == item.id }, set: { if !$0 { removing = nil } }),
                                    titleVisibility: .visible) {
                    Button(hqText("Remove"), role: .destructive) {
                        model.change(cart) { $0.lines.removeAll { $0.id == item.id } }
                    }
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
