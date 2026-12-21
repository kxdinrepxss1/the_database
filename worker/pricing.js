// Seller math: what a card nets after eBay takes its cut, and the most it is
// worth paying for it at a show.
//
// Kept free of imports and outside references on purpose. The Worker injects
// maxBuy's source into the page (maxBuy.toString()), so the phone runs exactly
// the function the unit tests run. Anything it needs has to live inside it.
//
// The sale price is what the buyer pays for the card. Free shipping is assumed:
// the seller's shipping cost comes out of the sale, which is how most
// low-dollar card listings work.

export function maxBuy(sale, settings, graded) {
  var s = settings || {};
  var price = Number(sale);
  if (!(price > 0)) return null;
  // The two numbers the answer depends on most. Guessing either would make a
  // confident-looking buy price that is simply wrong, so ask for them instead.
  if (s.fee_pct == null || s.fee_pct === "" || s.target_margin == null || s.target_margin === "") return null;
  var money = function (v) { var n = Number(v); return Number.isFinite(n) && n > 0 ? n : 0; };
  var feePct = Number(s.fee_pct), margin = Number(s.target_margin);
  if (!Number.isFinite(feePct) || !Number.isFinite(margin) || feePct < 0 || margin < 0) return null;
  var ship = money(graded ? s.ship_cost_graded : s.ship_cost_raw);
  var fees = price * feePct + money(s.fee_fixed);
  var net = price - fees - ship - money(s.supplies_cost);
  // Margin on the sale price: profit must be at least margin x sale.
  // Margin on cost (return on investment): profit must be at least margin x
  // what was paid, so the most to pay is net / (1 + margin).
  var limit = s.margin_basis === "cost" ? net / (1 + margin) : net - margin * price;
  // Rounded down to the cent: an offer a cent over the line is over the line.
  var max = limit > 0 ? Math.floor(limit * 100 + 1e-9) / 100 : 0;
  var round = function (v) { return Math.round(v * 100) / 100; };
  return { sale: round(price), fees: round(fees), ship: round(ship), net: round(net), maxBuy: max, profitAtMax: round(net - max) };
}
