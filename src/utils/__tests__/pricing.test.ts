import { calculateDiscount, cartTotals, roundMoney } from '@utils/pricing';

const line = (price, quantity) => ({ id: String(price), menuItem: { id: String(price), price }, quantity });
const welcome20 = { code: 'WELCOME20', discount_type: 'percentage', discount_value: 20, max_discount: 10, min_order_value: 15 };
const flat5 = { code: 'FLAT5OFF', discount_type: 'fixed', discount_value: 5, max_discount: 5, min_order_value: 25 };

describe('roundMoney', () => {
  it('rounds half cents up, including values binary floats store slightly low', () => {
    expect(roundMoney(1.005)).toBe(1.01);
    expect(roundMoney(0.8990000000000001)).toBe(0.9);
  });
});

describe('calculateDiscount', () => {
  it('is zero without a promo', () => {
    expect(calculateDiscount(null, 50)).toBe(0);
  });

  it('takes a percentage of the subtotal', () => {
    expect(calculateDiscount(welcome20, 17.98)).toBe(3.6);
  });

  it('caps a percentage discount at max_discount', () => {
    expect(calculateDiscount(welcome20, 200)).toBe(10);
  });

  it('gives a fixed amount, never more than the subtotal', () => {
    expect(calculateDiscount(flat5, 30)).toBe(5);
    expect(calculateDiscount({ ...flat5, min_order_value: 0 }, 3)).toBe(3);
  });

  it('drops to zero when the cart falls below the promo minimum', () => {
    expect(calculateDiscount(welcome20, 14.99)).toBe(0);
  });
});

describe('cartTotals', () => {
  it('matches the amounts the server test expects for 2 burgers and fries', () => {
    // Same order as supabase/tests/behaviour.sql: 23.47 / 1.17 / 24.64
    const totals = cartTotals([line(8.99, 2), line(5.49, 1)], { delivery_fee: 0 }, null);
    expect(totals).toEqual({ subtotal: 23.47, deliveryFee: 0, tax: 1.17, discount: 0, total: 24.64 });
  });

  it('applies delivery fee and promo', () => {
    const totals = cartTotals([line(8.99, 2)], { delivery_fee: 3.99 }, welcome20);
    expect(totals).toEqual({ subtotal: 17.98, deliveryFee: 3.99, tax: 0.9, discount: 3.6, total: 19.27 });
  });

  it('handles an empty cart', () => {
    expect(cartTotals([], null, null)).toEqual({ subtotal: 0, deliveryFee: 0, tax: 0, discount: 0, total: 0 });
  });
});
