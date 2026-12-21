// The max-buy formula. The settings and expected results come from a real
// eBay transaction report (Oct-Dec 2026), and every number was worked by hand.
import { maxBuy } from "../worker/pricing.js";

let failed = false;
function check(name, got, want) {
  const ok = JSON.stringify(got) === JSON.stringify(want);
  console.log(`${ok ? "ok  " : "FAIL"} ${name}${ok ? "" : `: got ${JSON.stringify(got)}, want ${JSON.stringify(want)}`}`);
  if (!ok) failed = true;
}

// 13.25% final value fee and ~13% Promoted Listings, both charged on card +
// shipping + tax; $0.30 / $0.40 fixed; buyer pays $1.36 for an envelope that
// costs $1.36, or $6.00 for a $5.80 Ground Advantage label; ~7% tax; $0.21
// supplies; 20% of the sale price as profit.
const real = {
  fee_pct: 0.1325, ad_rate: 0.13, fee_fixed: 0.30, fee_fixed_high: 0.40, tax_rate: 0.07,
  ship_charge_raw: 1.36, ship_cost_raw: 1.36, ship_charge_graded: 6.00, ship_cost_graded: 5.80,
  supplies_cost: 0.21, target_margin: 0.20, margin_basis: "sale",
};

// $3 raw: order (3 + 1.36) x 1.07 = 4.6652; percent fees 4.6652 x 0.1325 = 0.6181,
// ads 4.6652 x 0.13 = 0.6065, fixed 0.30 -> fees 1.5246.
// net 3 + 1.36 - 1.5246 - 1.36 - 0.21 = 1.2654; limit 1.2654 - 0.60 = 0.6654.
check("$3 raw card at the seller's real costs", maxBuy(3, real, false),
  { sale: 3, fees: 1.52, adFee: 0.61, fixed: 0.3, shipping: 0, net: 1.27, maxBuy: 0.66, profitAtMax: 0.61 });

// The transaction report's own $3.00 + $1.36 envelope sales: 13.25% variable fee
// of $0.62-0.63 and an ad fee near $0.57-0.61, so the model sits on the record.
check("fees on a $3 sale match the report to the cent", maxBuy(3, real, false).fees >= 1.5 && maxBuy(3, real, false).fees <= 1.55, true);

// Without the ad: fees 0.6181 + 0.30 = 0.9181, net 1.8719, limit 1.2719.
check("the same card without Promoted Listings", maxBuy(3, real, false, { promoted: false }).maxBuy, 1.27);

// $50 graded: order 56 x 1.07 = 59.92; fees 59.92 x 0.2625 = 15.729 + 0.40 = 16.129.
// net 50 + 6 - 16.129 - 5.80 - 0.21 = 33.861; limit 33.861 - 10 = 23.861.
check("graded card uses graded shipping and the higher fixed fee", maxBuy(50, real, true).maxBuy, 23.86);
check("graded shipping nets the label against what the buyer paid", maxBuy(50, real, true).shipping, -0.2);

// The $0.40 fixed fee starts once the order passes $10, tax included.
// $8.50: order (8.50 + 1.36) x 1.07 = 10.55 -> $0.40.
check("orders over $10 pay the higher fixed fee", maxBuy(8.5, real, false).fixed, 0.4);
// $7: order 8.36 x 1.07 = 8.95 -> $0.30.
check("orders up to $10 pay the lower one", maxBuy(7, real, false).fixed, 0.3);
check("with no higher fee set, the lower one applies throughout",
  maxBuy(50, { ...real, fee_fixed_high: null }, true).fixed, 0.3);

// Margin on cost: limit = net / (1 + margin). $3: 1.2654 / 1.2 = 1.0545.
check("margin on cost divides by 1 + margin", maxBuy(3, { ...real, margin_basis: "cost" }, false).maxBuy, 1.05);

// A card that cannot cover its own costs is worth nothing, not a negative
// number. $1: order 2.36 x 1.07 = 2.5252; fees 0.6629 + 0.30 = 0.9629;
// net 1 + 1.36 - 0.9629 - 1.36 - 0.21 = -0.1729.
check("a $1 promoted card loses money", maxBuy(1, real, false).net, -0.17);
check("so its max buy is zero", maxBuy(1, real, false).maxBuy, 0);

// Without the fields added for real shipping, the seller is assumed to pay
// shipping out of the sale (the original model), so old settings still work.
const simple = { fee_pct: 0.136, fee_fixed: 0.40, ship_cost_raw: 0.70, target_margin: 0.40 };
check("settings without buyer-paid shipping still work", maxBuy(3, simple, false).maxBuy, 0.29);

check("missing fee rate gives no answer", maxBuy(3, { ...real, fee_pct: null }, false), null);
check("missing margin gives no answer", maxBuy(3, { ...real, target_margin: "" }, false), null);
check("no settings at all gives no answer", maxBuy(3, null, false), null);
check("no price gives no answer", maxBuy(0, real, false), null);

// Floating point must not move a cent across the line.
check("exact cents survive floating point", maxBuy(10, { fee_pct: 0.2, target_margin: 0.47 }, false).maxBuy, 3.3);

// The page runs this function from its source text, so it must not lean on
// anything outside itself.
const rebuilt = new Function(`return (${maxBuy.toString()})`)();
check("works when rebuilt from its own source", rebuilt(3, real, false).maxBuy, 0.66);

if (failed) process.exit(1);
