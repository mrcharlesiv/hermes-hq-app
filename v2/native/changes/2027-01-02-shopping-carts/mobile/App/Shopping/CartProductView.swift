import SwiftUI

/// Showing a synced cart must never contact a merchant. Reuse only photos the
/// shopping cards already loaded, with an exact product and variant match.
struct CartProductView: View {
    let model: ShoppingCartPage
    let item: ShoppingCart.Line
    let cart: ShoppingCart
    var reviewing = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                             : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
        layout {
            thumbnail
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(.hq(.headline)).fixedSize(horizontal: false, vertical: true)
                if item.saved { Text(item.store).foregroundStyle(Color.hqLabel2) }
                if !item.options.isEmpty {
                    Text(item.options.map { $0.name + " · " + $0.value }.joined(separator: "   "))
                        .foregroundStyle(Color.hqLabel2)
                }
                if reviewing || item.qty > 1 {
                    Text(item.price.map { "\(item.qty) × " + price($0) } ?? (hqText("Quantity") + " · \(item.qty)"))
                        .foregroundStyle(Color.hqLabel2).monospacedDigit()
                }
                Text(item.price.map { price($0 * item.qty) } ?? hqText("Price pending"))
                    .font(.hq(.headline)).monospacedDigit().padding(.top, 2)
            }
            .font(.hq(.subheadline))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(Color.hqLabel)
    }

    private func price(_ value: Int) -> String {
        ShoppingCards.price(Double(value) / 100, currency: cart.currency)
    }

    private var thumbnail: some View {
        let side: CGFloat = reviewing ? 60 : 86
        return ZStack {
            Color.hqAccentSoft
            if let image = cachedImage {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "bag.fill").symbolRenderingMode(.hierarchical)
                    .font(.system(size: side * 0.42, weight: .medium)).foregroundStyle(Color.hqTintText)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityHidden(true)
    }

    // The More page doesn't own a chat. Remember only which URL worked, in
    // memory, and leave all image storage and eviction to MediaLoader.
    private static let lastPhoto: NSCache<NSArray, NSURL> = {
        let cache = NSCache<NSArray, NSURL>()
        cache.countLimit = 120
        return cache
    }()

    static func photoSources(_ item: ShoppingCart.Line, currency: String, products: [ShoppingCards.Product]) -> [URL] {
        let match = products.first { product in
            product.store == item.store && product.currency == currency && product.title == item.title &&
                item.sameOptions(product.options.map(ShoppingCart.Option.init)) &&
                ShoppingCart.productURL(product.url) == item.url
        }
        var urls = match?.images ?? []
        // A store page can represent many colors and sizes.
        if item.options.isEmpty, let page = match?.url ?? URL(string: item.url),
           let fallback = ProductPhotoResolver.cachedResolved(for: [page]) {
            urls.append(fallback)
        }
        return urls
    }

    private var cachedImage: UIImage? {
        guard let target = model.target else { return nil }
        let identity = [model.context.account.id, target.profile, target.sid, item.id, item.url, item.store, item.title, cart.currency]
        let key = NSArray(array: identity + item.options.flatMap { [$0.name, $0.value] })
        var urls = Self.photoSources(item, currency: cart.currency, products: model.products)
        if urls.isEmpty, let prior = Self.lastPhoto.object(forKey: key) { urls = [prior as URL] }
        for candidate in urls {
            let attachment = MessageAttachment(kind: .image, source: .remote(candidate),
                name: candidate.lastPathComponent.isEmpty ? "Photo" : candidate.lastPathComponent)
            if let image = MediaLoader.shared.cachedImage(attachment, context: ShoppingPhotoView.context, maxPixel: 160) {
                Self.lastPhoto.setObject(candidate as NSURL, forKey: key)
                return image
            }
        }
        return nil
    }
}
