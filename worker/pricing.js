// Seller math: what a card nets after eBay takes its cut, and the most it is
// worth paying for it at a show.
//
// Kept free of imports and outside references on purpose. The Worker injects
// maxBuy's source into the page (maxBuy.toString()), so the phone runs exactly
// the function the unit tests run. Anything it needs has to live inside it.
//
// Modelled on how eBay actually charged this seller (transaction report,
// Oct-Dec 2026), not on the published headline rate:
//   * the final value fee and the Promoted Listings fee are both a percentage
//     of the whole order -- card + shipping the buyer paid + sales tax;
//   * the fixed per-order fee is one amount up to a $10 order and a higher
//     one above it;
//   * the buyer pays shipping, and the seller buys the label.
//
// options.promoted (default true) counts the Promoted Listings fee. Show mode
// can call it both ways to show the price with and without the ad.

export function maxBuy(sale, settings, graded, options) {
  var s = settings || {};
  var opts = options || {};
  var price = Number(sale);
  if (!(price > 0)) return null;
  // The two numbers the answer depends on most. Guessing either would make a
  // confident-looking buy price that is simply wrong, so ask for them instead.
  if (s.fee_pct == null || s.fee_pct === "" || s.target_margin == null || s.target_margin === "") return null;
  var num = function (v) { var n = Number(v); return Number.isFinite(n) && n > 0 ? n : 0; };
  var feePct = Number(s.fee_pct), margin = Number(s.target_margin);
  if (!Number.isFinite(feePct) || !Number.isFinite(margin) || feePct < 0 || margin < 0) return null;
  var adPct = opts.promoted === false ? 0 : num(s.ad_rate);
  var charge = num(graded ? s.ship_charge_graded : s.ship_charge_raw);
  var label = num(graded ? s.ship_cost_graded : s.ship_cost_raw);
  var order = (price + charge) * (1 + num(s.tax_rate));
  var fixedLow = num(s.fee_fixed);
  var fixed = order > 10 && s.fee_fixed_high != null && s.fee_fixed_high !== "" ? num(s.fee_fixed_high) : fixedLow;
  var percentFees = order * feePct;
  var adFee = order * adPct;
  var fees = percentFees + adFee + fixed;
  var net = price + charge - fees - label - num(s.supplies_cost);
  // Margin on the sale price: profit must be at least margin x sale.
  // Margin on cost (return on investment): profit must be at least margin x
  // what was paid, so the most to pay is net / (1 + margin).
  var limit = s.margin_basis === "cost" ? net / (1 + margin) : net - margin * price;
  // Rounded down to the cent: an offer a cent over the line is over the line.
  var max = limit > 0 ? Math.floor(limit * 100 + 1e-9) / 100 : 0;
  var round = function (v) { return Math.round(v * 100) / 100; };
  return {
    sale: round(price), fees: round(fees), adFee: round(adFee), fixed: round(fixed),
    shipping: round(label - charge), net: round(net), maxBuy: max, profitAtMax: round(net - max)
  };
}
