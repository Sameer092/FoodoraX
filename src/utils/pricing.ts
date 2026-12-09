import { TAX_RATE } from '@config/constant';

// Price maths for the cart and checkout screens. The server calculates the
// real amounts again in place_order(); these functions only make the
// preview match what the server will charge. Keep them in step with
// supabase/migrations/016_security_hardening.sql.

export const roundMoney = (value) => Math.round((Number(value) + Number.EPSILON) * 100) / 100;

export function calculateDiscount(promo, subtotal) {
  if (!promo) return 0;
  if (subtotal < Number(promo.min_order_value || 0)) return 0;

  let discount;
  if (promo.discount_type === 'percentage') {
    discount = subtotal * (Number(promo.discount_value) / 100);
    if (promo.max_discount != null) discount = Math.min(discount, Number(promo.max_discount));
  } else {
    discount = Number(promo.discount_value);
  }
  return roundMoney(Math.max(0, Math.min(discount, subtotal)));
}

export function cartTotals(items, restaurant, promo) {
  const subtotal = roundMoney((items || []).reduce((sum, i) => sum + Number(i.menuItem.price) * i.quantity, 0));
  const deliveryFee = roundMoney((restaurant && restaurant.delivery_fee) || 0);
  const tax = roundMoney(subtotal * TAX_RATE);
  const discount = calculateDiscount(promo, subtotal);
  const total = roundMoney(Math.max(0, subtotal + deliveryFee + tax - discount));
  return { subtotal, deliveryFee, tax, discount, total };
}
