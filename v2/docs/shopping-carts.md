# Shopping with a Hermes Bot

Ask a Bot in a personal chat to find products. Choose the exact options on a product and use **Add to cart**. On iPhone and iPad, open the product to see this action. A different option may need a new price.

Open the cart from the chat in one action. **More → Carts** takes two actions, or one with a saved pin. Choose a cart to see its items, saved products, remaining budget and approval history. Open the original chat to request checkout. Searching for “basket” or “checkout” also opens Carts.

Carts require a writable Hermes gateway with revisioned profile metadata. Shopping cards require a Bot that can use `show_products` and `order_card`. Carts are unavailable in group chats, on OpenClaw or hosted HQ accounts, and in the Microsoft Store build.

## Reviewing an order

1. Set a budget for the whole cart. It includes previous approvals, delivery, fees and tax. Lock items to prevent accidental edits. Save anything you want to exclude from this purchase for later.
2. Select **Prepare checkout** for one store and review the request. Each quote can include up to 20 different items. Save any extras for later. Sending the request asks the Bot for a new quote. It gives the Bot no permission to place an order.
3. Check the products, quantities, options, store, delivery information, payment method and final total on the order card. Cancel if anything looks wrong. When using a payment service, complete its own review as well.
4. Verify payment and fulfillment with the merchant. A submitted approval or a payment service opening does **not** establish that the merchant charged you or placed the order.

The app checks the order against the cart before forwarding approval. When a budget is set, the total must be final and within the remaining amount. A price from an earlier product listing can differ from a fresh quote. Every store needs its own review. These controls apply to checkout through the cart on supported versions of HQ. They cannot restrict instructions given directly to a Bot or a purchase at a merchant outside this flow.

## Recovery and privacy

- If an edit conflicts with another device, refresh and review the latest cart. HQ never merges approvals.
- If a quote is missing or no longer matches, check the original conversation and any unconfirmed messages. Cancel a waiting order card before ending the review and requesting another quote.
- If an approval is interrupted, check the store and payment provider before taking further action. HQ reserves the amount before sending the decision and never retries a purchase automatically. A reservation can remain even when the service did not receive the approval.
- Clearing a cart removes its saved items, budget and history from synced cart storage. It cannot cancel a merchant order or erase messages in the original conversation.
- Each Bot stores one revisioned document in `hermes-hq-sync.shoppingCarts`. It contains conversation identifiers, product links and selections, prices, locks, budget, review timestamps and attempted totals. Only include public product links. Addresses, payment credentials and checkout links do not belong in this document. The Bot receives selected product details in the chat when checkout is requested.

## Release verification

Use fictional gateways and isolated simulator accounts. From `v2/`, run the desktop build before Playwright. The fixture covers a stale revision, a failed write acknowledgement, two simultaneous approvers, a changed variant, cancellation, keyboard use and a matching store request.

```sh
npm run build
npx tsx --test tests/carts.test.ts tests/grocery-order.test.ts tests/int19-cards.test.ts
npx playwright test tests/carts.spec.ts tests/order-review.spec.ts tests/placement-workspace.spec.ts
bash scripts/check-mobile-regressions.sh ShoppingCartTests ShoppingCardsTests GroceryOrderTests MoreSearchTests TabOrderTests
npm run build:ios
HQ_SIM_MORE=carts npm run test:ios-native
HQ_SIM_MORE=carts HQ_SIM_APPEARANCE=dark HQ_SIM_DEVICE=com.apple.CoreSimulator.SimDeviceType.iPad-mini-A17-Pro npm run test:ios-native
```

Before release, confirm the payment handoff with an authorized merchant sandbox for each supported provider. Check a changed price, a declined approval, an interrupted handoff, a successful order and a partial multi-store purchase. Verify the merchant’s records separately. The synthetic gateway exercises HQ’s behavior and cannot verify a provider’s charging or fulfillment behavior.
