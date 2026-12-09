import { supabase, removeChannel, isMissingFunction } from '@library/supabase';
import { cartTotals } from '@utils/pricing';

// Orders are created by the database function place_order(): it reads the
// prices from the menu, checks the restaurant, the address and the promo
// code, and calculates tax and total. The app sends only what was chosen.
export async function createOrder(payload) {
  const { data, error } = await supabase.rpc('place_order', {
    p_restaurant_id: payload.restaurantId,
    p_delivery_address_id: payload.deliveryAddressId,
    p_items: payload.items.map((i) => ({ menu_item_id: i.menuItem.id, quantity: i.quantity })),
    p_payment_method: payload.paymentMethod,
    p_promo_code: payload.promoCode || null,
    p_special_instructions: payload.specialInstructions || null,
  });
  if (isMissingFunction(error)) return createOrderLegacy(payload);
  if (error) throw error;
  return data;
}

// Path for a project where migration 016 is not applied yet. The totals
// come from the client here, which is the hole 016 closes; after 016 the
// database refuses this insert and only place_order() works.
async function createOrderLegacy(payload) {
  const totals = cartTotals(payload.items, payload.restaurant, payload.promo);
  const { data: order, error } = await supabase
    .from('orders')
    .insert({
      customer_id: payload.customerId,
      restaurant_id: payload.restaurantId,
      delivery_address_id: payload.deliveryAddressId,
      status: 'pending',
      subtotal: totals.subtotal,
      delivery_fee: totals.deliveryFee,
      tax_amount: totals.tax,
      discount_amount: totals.discount,
      total_amount: totals.total,
      payment_method: payload.paymentMethod,
      promo_code: payload.promoCode,
      special_instructions: payload.specialInstructions,
      estimated_delivery_time: new Date(Date.now() + 45 * 60 * 1000).toISOString(),
    })
    .select()
    .single();
  if (error) throw error;

  const { error: itemsError } = await supabase.from('order_items').insert(
    payload.items.map((i) => ({
      order_id: order.id,
      menu_item_id: i.menuItem.id,
      name: i.menuItem.name,
      quantity: i.quantity,
      unit_price: i.menuItem.price,
      total_price: i.menuItem.price * i.quantity,
    })),
  );
  if (itemsError) throw itemsError;
  return order;
}

export async function getById(orderId) {
  const { data, error } = await supabase
    .from('orders')
    .select(`
      *,
      customer:users!orders_customer_id_fkey(id, full_name, phone, avatar_url),
      restaurant:restaurants(id, name, address, phone, logo_url, latitude, longitude),
      rider:users!orders_rider_id_fkey(id, full_name, phone, avatar_url),
      items:order_items(*, menu_item:menu_items(id, name, image_url)),
      delivery_address:delivery_addresses(*)
    `)
    .eq('id', orderId)
    .single();
  if (error) throw error;
  return data;
}

export async function getCustomerOrders(customerId) {
  const { data, error } = await supabase
    .from('orders')
    .select('*, restaurant:restaurants(id, name, logo_url), items:order_items(id, name, quantity)')
    .eq('customer_id', customerId)
    .order('created_at', { ascending: false });
  if (error) throw error;
  return data || [];
}

export async function getOrdersByRestaurants(restaurantIds) {
  if (!restaurantIds.length) return [];
  const { data, error } = await supabase
    .from('orders')
    .select(`
      *,
      customer:users!orders_customer_id_fkey(id, full_name, phone),
      rider:users!orders_rider_id_fkey(id, full_name, phone),
      restaurant:restaurants(id, name, logo_url),
      items:order_items(id, name, quantity)
    `)
    .in('restaurant_id', restaurantIds)
    .order('created_at', { ascending: false });
  if (error) throw error;
  return data || [];
}

export async function getAvailableDeliveries() {
  const { data, error } = await supabase
    .from('orders')
    .select('*, restaurant:restaurants(id, name, address, latitude, longitude), delivery_address:delivery_addresses(address_line1, city, latitude, longitude)')
    .eq('status', 'ready')
    .is('rider_id', null)
    .order('created_at', { ascending: true });
  if (error) throw error;
  return data || [];
}

export async function getRiderActiveDelivery(riderId) {
  const { data, error } = await supabase
    .from('orders')
    .select(`
      *,
      customer:users!orders_customer_id_fkey(id, full_name, phone),
      restaurant:restaurants(id, name, address, latitude, longitude, phone),
      delivery_address:delivery_addresses(*),
      items:order_items(id, name, quantity, unit_price)
    `)
    .eq('rider_id', riderId)
    .in('status', ['ready', 'picked_up'])
    .maybeSingle();
  if (error) throw error;
  return data;
}

export async function updateStatus(orderId, status, updates = {}) {
  const timestamps = {};
  if (status === 'accepted') timestamps.accepted_at = new Date().toISOString();
  if (status === 'preparing') timestamps.prepared_at = new Date().toISOString();
  if (status === 'picked_up') timestamps.picked_up_at = new Date().toISOString();
  if (status === 'delivered') timestamps.delivered_at = new Date().toISOString();
  if (status === 'cancelled') timestamps.cancelled_at = new Date().toISOString();

  const { data, error } = await supabase
    .from('orders')
    .update({ status, ...timestamps, ...updates })
    .eq('id', orderId)
    .select()
    .single();
  if (error) throw error;
  return data;
}

export async function assignRider(orderId, riderId) {
  const { data, error } = await supabase
    .from('orders')
    .update({ rider_id: riderId })
    .eq('id', orderId)
    .select()
    .single();
  if (error) throw error;
  return data;
}

// Checks one promo code on the server. The table itself is not readable by
// clients any more, so codes cannot be listed.
export async function validatePromo(code, subtotal) {
  const { data, error } = await supabase.rpc('validate_promo', { p_code: code, p_subtotal: subtotal });
  if (isMissingFunction(error)) return validatePromoLegacy(code, subtotal);
  if (error) throw error;
  return data;
}

async function validatePromoLegacy(code, subtotal) {
  const { data } = await supabase.from('promo_codes').select('*').eq('code', code.trim().toUpperCase()).eq('is_active', true).maybeSingle();
  if (!data) throw new Error('Invalid promo code');
  if (data.expires_at && new Date(data.expires_at) < new Date()) throw new Error('Promo code expired');
  if (subtotal < data.min_order_value) throw new Error(`Minimum order of $${data.min_order_value} required`);
  return data;
}

export function subscribeToOrder(orderId, callback) {
  const name = `order-${orderId}`;
  supabase.getChannels().filter((c) => c.topic === `realtime:${name}`).forEach((c) => removeChannel(c));
  const channel = supabase.channel(name);
  channel
    .on('postgres_changes', { event: 'UPDATE', schema: 'public', table: 'orders', filter: `id=eq.${orderId}` }, (payload) => callback(payload.new))
    .subscribe();
  return channel;
}

export function subscribeToRestaurantOrders(restaurantId, callback) {
  const name = `restaurant-orders-${restaurantId}`;
  supabase.getChannels().filter((c) => c.topic === `realtime:${name}`).forEach((c) => removeChannel(c));
  const channel = supabase.channel(name);
  channel
    .on('postgres_changes', { event: '*', schema: 'public', table: 'orders', filter: `restaurant_id=eq.${restaurantId}` }, (payload) => callback(payload.new))
    .subscribe();
  return channel;
}
