import reducer from '@store/Cart/reducers';

const burger = { id: 'm1', name: 'Burger', price: 8.99 };
const fries = { id: 'm2', name: 'Fries', price: 5.49 };
const restaurant = { id: 'r1', name: 'Burger Republic' };

const run = (actions) => actions.reduce((state, action) => reducer(state, action), undefined).cart;

describe('cart reducer', () => {
  it('starts empty', () => {
    const cart = run([{ type: '@@INIT' }]);
    expect(cart.get('items')).toEqual([]);
    expect(cart.get('restaurant')).toBeNull();
  });

  it('adds a new line, then raises the quantity when the same item is added again', () => {
    const cart = run([
      { type: 'CART_ADD', payload: { menuItem: burger, restaurant } },
      { type: 'CART_ADD', payload: { menuItem: burger, restaurant } },
      { type: 'CART_ADD', payload: { menuItem: fries, restaurant } },
    ]);
    expect(cart.get('items').map((i) => [i.id, i.quantity])).toEqual([['m1', 2], ['m2', 1]]);
    expect(cart.get('restaurant')).toEqual(restaurant);
  });

  it('removes a line when its quantity is set to zero', () => {
    const cart = run([
      { type: 'CART_ADD', payload: { menuItem: burger, restaurant } },
      { type: 'CART_ADD', payload: { menuItem: fries, restaurant } },
      { type: 'CART_UPDATE_QTY', payload: { id: 'm1', quantity: 0 } },
    ]);
    expect(cart.get('items').map((i) => i.id)).toEqual(['m2']);
    expect(cart.get('restaurant')).toEqual(restaurant);
  });

  it('forgets the restaurant when the last line is removed', () => {
    const cart = run([
      { type: 'CART_ADD', payload: { menuItem: burger, restaurant } },
      { type: 'CART_REMOVE', payload: 'm1' },
    ]);
    expect(cart.get('items')).toEqual([]);
    expect(cart.get('restaurant')).toBeNull();
  });

  it('clears items, promo and discount together', () => {
    const cart = run([
      { type: 'CART_ADD', payload: { menuItem: burger, restaurant } },
      { type: 'CART_SET_PROMO', payload: { code: 'WELCOME20' } },
      { type: 'CART_SET_DISCOUNT', payload: 1.8 },
      { type: 'CART_CLEAR' },
    ]);
    expect(cart.get('items')).toEqual([]);
    expect(cart.get('promo')).toBeNull();
    expect(cart.get('discount')).toBe(0);
  });
});
