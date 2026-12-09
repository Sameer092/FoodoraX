-- Behaviour tests for the database rules.
-- Each test runs one statement as a given user and states whether it
-- must work ('ok') or must be refused ('blocked'). "Refused" means an
-- error or zero rows, because row level security hides rows silently.
-- Statements expected to be blocked are always rolled back.
-- Run through supabase/tests/run.sh.

\set QUIET on
\pset format unaligned
\pset tuples_only on

DROP SCHEMA IF EXISTS tests CASCADE;
CREATE SCHEMA tests;
GRANT USAGE ON SCHEMA tests TO anon, authenticated;

CREATE TABLE tests.results (n SERIAL PRIMARY KEY, label TEXT, expected TEXT, passed BOOLEAN, detail TEXT);
CREATE TABLE tests.ids (k TEXT PRIMARY KEY, v UUID NOT NULL);

CREATE FUNCTION tests.id(p_k TEXT) RETURNS UUID LANGUAGE sql STABLE SECURITY DEFINER AS $$
  SELECT v FROM tests.ids WHERE k = p_k;
$$;

-- Run p_sql as p_uid (NULL = not signed in).
CREATE FUNCTION tests.as_user(p_uid UUID, p_expect TEXT, p_label TEXT, p_sql TEXT) RETURNS VOID
LANGUAGE plpgsql AS $$
DECLARE
  v_rows BIGINT := -1;
  v_err TEXT := NULL;
  v_role TEXT := CASE WHEN p_uid IS NULL THEN 'anon' ELSE 'authenticated' END;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', COALESCE(p_uid::TEXT, ''), TRUE);
  PERFORM set_config('request.jwt.claim.role', v_role, TRUE);
  EXECUTE format('SET LOCAL ROLE %I', v_role);
  BEGIN
    EXECUTE p_sql;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF p_expect = 'blocked' THEN
      RAISE EXCEPTION 'TESTS_ROLLBACK';
    END IF;
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'TESTS_ROLLBACK' THEN
      v_err := SQLERRM;
      v_rows := -1;
    END IF;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.sub', '', TRUE);
  PERFORM set_config('request.jwt.claim.role', '', TRUE);

  INSERT INTO tests.results (label, expected, passed, detail)
  VALUES (
    p_label, p_expect,
    CASE p_expect WHEN 'ok' THEN v_err IS NULL AND v_rows > 0 ELSE v_err IS NOT NULL OR v_rows = 0 END,
    COALESCE(v_err, v_rows || ' row(s)')
  );
END;
$$;

-- Assert a fact, checked with full rights.
CREATE FUNCTION tests.check(p_label TEXT, p_ok BOOLEAN) RETURNS VOID LANGUAGE sql AS $$
  INSERT INTO tests.results (label, expected, passed, detail)
  VALUES (p_label, 'true', COALESCE(p_ok, FALSE), COALESCE(p_ok, FALSE)::TEXT);
$$;

-- ── People ───────────────────────────────────────────────
INSERT INTO tests.ids VALUES
  ('admin',  'ad000000-0000-0000-0000-000000000001'),
  ('burger', 'a0000000-0000-0000-0000-000000000011'),  -- owner of Burger Republic (demo data)
  ('cust1',  '11111111-0000-0000-0000-000000000001'),
  ('cust2',  '11111111-0000-0000-0000-000000000002'),
  ('cust3',  '11111111-0000-0000-0000-000000000003'),
  ('owner1', '22222222-0000-0000-0000-000000000001'),
  ('owner2', '22222222-0000-0000-0000-000000000002'),
  ('rider1', '33333333-0000-0000-0000-000000000001'),
  ('rider2', '33333333-0000-0000-0000-000000000002'),
  ('evil',   '44444444-0000-0000-0000-000000000001'),
  ('r_burger', 'b0000000-0000-0000-0000-000000000001'),
  ('r_pizza',  'b0000000-0000-0000-0000-000000000002');

-- Sign-ups go through the real trigger, as they do in Supabase.
INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  (tests.id('cust1'),  'cust1@test.dev',  '{"full_name":"Cust One","role":"customer"}'),
  (tests.id('cust2'),  'cust2@test.dev',  '{"full_name":"Cust Two","role":"customer"}'),
  (tests.id('cust3'),  'cust3@test.dev',  '{"full_name":"Cust Three"}'),
  (tests.id('owner1'), 'owner1@test.dev', '{"full_name":"Owner One","role":"restaurant_owner","restaurant_name":"Test Kitchen","restaurant_cuisine":"Thai, Noodles","restaurant_address":"1 Test St","restaurant_city":"San Francisco"}'),
  (tests.id('owner2'), 'owner2@test.dev', '{"full_name":"Owner Two","role":"restaurant_owner","restaurant_name":"Pending Kitchen","restaurant_address":"2 Test St","restaurant_city":"San Francisco"}'),
  (tests.id('rider1'), 'rider1@test.dev', '{"full_name":"Rider One","role":"rider","vehicle_type":"Bicycle","vehicle_number":"B-1"}'),
  (tests.id('rider2'), 'rider2@test.dev', '{"full_name":"Rider Two","role":"rider"}'),
  (tests.id('evil'),   'evil@test.dev',   '{"full_name":"Evil","role":"admin"}');

INSERT INTO tests.ids SELECT 'r_test', id FROM restaurants WHERE owner_id = tests.id('owner1');
INSERT INTO tests.ids SELECT 'r_pending', id FROM restaurants WHERE owner_id = tests.id('owner2');
INSERT INTO tests.ids SELECT 'm_burger', id FROM menu_items WHERE name = 'Classic Smash Burger';
INSERT INTO tests.ids SELECT 'm_fries', id FROM menu_items WHERE name = 'Loaded Fries';
INSERT INTO tests.ids SELECT 'm_pizza', id FROM menu_items WHERE name = 'Margherita';

-- ── Sign-up ──────────────────────────────────────────────
SELECT tests.check('sign-up with role=admin in metadata creates a customer',
  (SELECT role = 'customer' FROM users WHERE id = tests.id('evil')));
SELECT tests.check('sign-up without a role creates a customer',
  (SELECT role = 'customer' FROM users WHERE id = tests.id('cust3')));
SELECT tests.check('rider sign-up creates an unverified rider profile with vehicle details',
  (SELECT NOT is_verified AND vehicle_type = 'Bicycle' AND vehicle_number = 'B-1' FROM riders WHERE id = tests.id('rider1')));
SELECT tests.check('owner sign-up creates an unverified restaurant from metadata',
  (SELECT NOT is_verified AND name = 'Test Kitchen' AND cuisine_type = ARRAY['Thai','Noodles'] FROM restaurants WHERE id = tests.id('r_test')));
SELECT tests.check('owner sign-up creates a default menu category',
  EXISTS (SELECT 1 FROM menu_categories WHERE restaurant_id = tests.id('r_test') AND name = 'Main Menu'));

-- ── Users ────────────────────────────────────────────────
SELECT tests.as_user(tests.id('cust1'), 'ok', 'user edits own name',
  $$UPDATE users SET full_name = 'Cust Uno' WHERE id = tests.id('cust1')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'user makes self admin',
  $$UPDATE users SET role = 'admin' WHERE id = tests.id('cust1')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'user changes own role to rider',
  $$UPDATE users SET role = 'rider' WHERE id = tests.id('cust1')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'user edits another user',
  $$UPDATE users SET full_name = 'Hacked' WHERE id = tests.id('cust2')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'user reads an unrelated profile',
  $$SELECT 1 FROM users WHERE id = tests.id('cust2')$$);
SELECT tests.as_user(NULL, 'blocked', 'anonymous reads users',
  $$SELECT 1 FROM users$$);
SELECT tests.as_user(tests.id('admin'), 'ok', 'admin reads all users',
  $$SELECT 1 FROM users WHERE id = tests.id('cust2')$$);

-- ── Restaurants ──────────────────────────────────────────
SELECT tests.as_user(tests.id('owner2'), 'blocked', 'owner approves own restaurant',
  $$UPDATE restaurants SET is_verified = TRUE WHERE id = tests.id('r_pending')$$);
SELECT tests.as_user(tests.id('owner1'), 'blocked', 'owner features own restaurant',
  $$UPDATE restaurants SET is_featured = TRUE WHERE id = tests.id('r_test')$$);
SELECT tests.as_user(tests.id('owner1'), 'blocked', 'owner sets own rating',
  $$UPDATE restaurants SET avg_rating = 5, total_reviews = 999 WHERE id = tests.id('r_test')$$);
SELECT tests.as_user(tests.id('owner1'), 'blocked', 'owner edits another restaurant',
  $$UPDATE restaurants SET name = 'Hacked' WHERE id = tests.id('r_burger')$$);
SELECT tests.as_user(tests.id('owner1'), 'blocked', 'owner gives restaurant to another user',
  $$UPDATE restaurants SET owner_id = tests.id('owner2') WHERE id = tests.id('r_test')$$);
SELECT tests.as_user(tests.id('owner1'), 'ok', 'owner edits own restaurant details',
  $$UPDATE restaurants SET description = 'Fresh noodles', delivery_fee = 1.5, latitude = 37.78, longitude = -122.41 WHERE id = tests.id('r_test')$$);
SELECT tests.as_user(tests.id('owner1'), 'ok', 'owner creates a second restaurant (asking for verified + featured)',
  $$INSERT INTO restaurants (owner_id, name, address, city, is_verified, is_featured, avg_rating) VALUES (tests.id('owner1'), 'Second Kitchen', '3 Test St', 'San Francisco', TRUE, TRUE, 5)$$);
SELECT tests.check('…and it is stored unverified, not featured, rating 0',
  (SELECT NOT is_verified AND NOT is_featured AND avg_rating = 0 FROM restaurants WHERE name = 'Second Kitchen'));
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer creates a restaurant',
  $$INSERT INTO restaurants (owner_id, name, address, city) VALUES (tests.id('cust1'), 'Nope', 'x', 'y')$$);
SELECT tests.as_user(tests.id('admin'), 'ok', 'admin approves a restaurant',
  $$UPDATE restaurants SET is_verified = TRUE WHERE id = tests.id('r_test')$$);
SELECT tests.as_user(tests.id('owner1'), 'ok', 'owner adds a menu item to own restaurant',
  $$INSERT INTO menu_items (restaurant_id, name, price) VALUES (tests.id('r_test'), 'Pad Thai', 12.50)$$);
SELECT tests.as_user(tests.id('owner1'), 'blocked', 'owner adds a menu item to another restaurant',
  $$INSERT INTO menu_items (restaurant_id, name, price) VALUES (tests.id('r_burger'), 'Free Burger', 0)$$);
SELECT tests.as_user(tests.id('owner1'), 'blocked', 'owner changes a price at another restaurant',
  $$UPDATE menu_items SET price = 0.01 WHERE id = tests.id('m_burger')$$);

-- ── Riders ───────────────────────────────────────────────
SELECT tests.as_user(tests.id('rider2'), 'blocked', 'rider verifies self',
  $$UPDATE riders SET is_verified = TRUE WHERE id = tests.id('rider2')$$);
SELECT tests.as_user(tests.id('rider2'), 'blocked', 'unverified rider goes online',
  $$UPDATE riders SET status = 'online' WHERE id = tests.id('rider2')$$);
SELECT tests.as_user(tests.id('rider2'), 'ok', 'rider edits own vehicle details',
  $$UPDATE riders SET vehicle_number = 'M-2' WHERE id = tests.id('rider2')$$);
SELECT tests.as_user(tests.id('admin'), 'ok', 'admin verifies a rider',
  $$UPDATE riders SET is_verified = TRUE WHERE id = tests.id('rider1')$$);
SELECT tests.as_user(tests.id('rider1'), 'ok', 'verified rider goes online',
  $$UPDATE riders SET status = 'online' WHERE id = tests.id('rider1')$$);
SELECT tests.as_user(tests.id('rider1'), 'blocked', 'rider edits own delivery count and rating',
  $$UPDATE riders SET total_deliveries = 500, avg_rating = 5 WHERE id = tests.id('rider1')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer creates a rider profile for self',
  $$INSERT INTO riders (id, is_verified) VALUES (tests.id('cust1'), TRUE)$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer lists rider profiles (licence numbers)',
  $$SELECT 1 FROM riders$$);
SELECT tests.as_user(NULL, 'blocked', 'anonymous lists rider profiles',
  $$SELECT 1 FROM riders$$);
SELECT tests.as_user(tests.id('admin'), 'ok', 'admin lists rider profiles',
  $$SELECT 1 FROM riders$$);

-- ── Addresses ────────────────────────────────────────────
SELECT tests.as_user(tests.id('cust1'), 'ok', 'customer saves an address',
  $$INSERT INTO delivery_addresses (id, user_id, address_line1, city, latitude, longitude) VALUES ('aaaaaaaa-0000-0000-0000-000000000001', tests.id('cust1'), '500 Howard St', 'San Francisco', 37.7880, -122.3960)$$);
SELECT tests.as_user(tests.id('cust2'), 'ok', 'second customer saves an address',
  $$INSERT INTO delivery_addresses (id, user_id, address_line1, city, latitude, longitude) VALUES ('aaaaaaaa-0000-0000-0000-000000000002', tests.id('cust2'), '1 Ferry Building', 'San Francisco', 37.7955, -122.3937)$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer saves an address for someone else',
  $$INSERT INTO delivery_addresses (user_id, address_line1, city) VALUES (tests.id('cust2'), 'x', 'y')$$);
SELECT tests.as_user(tests.id('cust2'), 'blocked', 'customer reads another customer''s address',
  $$SELECT 1 FROM delivery_addresses WHERE user_id = tests.id('cust1')$$);
INSERT INTO tests.ids VALUES ('addr1', 'aaaaaaaa-0000-0000-0000-000000000001'), ('addr2', 'aaaaaaaa-0000-0000-0000-000000000002');

-- ── Placing orders ───────────────────────────────────────
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer inserts an order row directly with a made-up total',
  $$INSERT INTO orders (customer_id, restaurant_id, delivery_address_id, subtotal, total_amount, order_number) VALUES (tests.id('cust1'), tests.id('r_burger'), tests.id('addr1'), 0.01, 0.01, 'x')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer inserts an order already marked delivered',
  $$INSERT INTO orders (customer_id, restaurant_id, status, rider_id, rider_payout, subtotal, total_amount, order_number) VALUES (tests.id('cust1'), tests.id('r_burger'), 'delivered', tests.id('rider1'), 999, 1, 1, 'x')$$);

SELECT tests.as_user(tests.id('cust1'), 'ok', 'customer places an order (2 burgers + fries)',
  $$SELECT place_order(tests.id('r_burger'), tests.id('addr1'),
      jsonb_build_array(
        jsonb_build_object('menu_item_id', tests.id('m_burger'), 'quantity', 2),
        jsonb_build_object('menu_item_id', tests.id('m_fries'), 'quantity', 1)),
      'cash')$$);
INSERT INTO tests.ids SELECT 'o1', id FROM orders WHERE customer_id = tests.id('cust1') ORDER BY created_at DESC LIMIT 1;

SELECT tests.check('…prices come from the menu: subtotal 23.47, tax 1.17, total 24.64',
  (SELECT subtotal = 23.47 AND tax_amount = 1.17 AND delivery_fee = 0 AND discount_amount = 0 AND total_amount = 24.64
          AND status = 'pending' AND payment_status = 'pending'
   FROM orders WHERE id = tests.id('o1')));
SELECT tests.check('…order lines are copied from the menu',
  (SELECT COUNT(*) = 2 AND SUM(total_price) = 23.47 FROM order_items WHERE order_id = tests.id('o1')));
SELECT tests.check('…the restaurant owner gets a "New Order" notification',
  EXISTS (SELECT 1 FROM notifications WHERE user_id = tests.id('burger') AND title = 'New Order' AND data->>'orderId' = tests.id('o1')::TEXT));

SELECT tests.as_user(tests.id('cust2'), 'ok', 'second customer places an order with promo WELCOME20',
  $$SELECT place_order(tests.id('r_burger'), tests.id('addr2'),
      jsonb_build_array(jsonb_build_object('menu_item_id', tests.id('m_burger'), 'quantity', 2)),
      'card', 'welcome20', 'Ring the bell')$$);
INSERT INTO tests.ids SELECT 'o2', id FROM orders WHERE customer_id = tests.id('cust2') ORDER BY created_at DESC LIMIT 1;
SELECT tests.check('…discount is 20% of 17.98 = 3.60, total 15.28, promo use counted',
  (SELECT discount_amount = 3.60 AND total_amount = 15.28 AND promo_code = 'WELCOME20' FROM orders WHERE id = tests.id('o2'))
  AND (SELECT used_count = 1 FROM promo_codes WHERE code = 'WELCOME20'));
SELECT tests.as_user(tests.id('cust2'), 'blocked', 'same customer uses the same promo code again',
  $$SELECT place_order(tests.id('r_burger'), tests.id('addr2'),
      jsonb_build_array(jsonb_build_object('menu_item_id', tests.id('m_burger'), 'quantity', 2)), 'cash', 'WELCOME20')$$);

SELECT tests.as_user(tests.id('cust1'), 'blocked', 'order with another customer''s address',
  $$SELECT place_order(tests.id('r_burger'), tests.id('addr2'),
      jsonb_build_array(jsonb_build_object('menu_item_id', tests.id('m_burger'), 'quantity', 2)), 'cash')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'order with an item from a different restaurant',
  $$SELECT place_order(tests.id('r_burger'), tests.id('addr1'),
      jsonb_build_array(jsonb_build_object('menu_item_id', tests.id('m_pizza'), 'quantity', 2)), 'cash')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'order with quantity 0',
  $$SELECT place_order(tests.id('r_burger'), tests.id('addr1'),
      jsonb_build_array(jsonb_build_object('menu_item_id', tests.id('m_burger'), 'quantity', 0)), 'cash')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'order with a negative quantity',
  $$SELECT place_order(tests.id('r_burger'), tests.id('addr1'),
      jsonb_build_array(
        jsonb_build_object('menu_item_id', tests.id('m_burger'), 'quantity', 5),
        jsonb_build_object('menu_item_id', tests.id('m_fries'), 'quantity', -4)), 'cash')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'order with an empty cart',
  $$SELECT place_order(tests.id('r_burger'), tests.id('addr1'), '[]'::jsonb, 'cash')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'order below the restaurant minimum',
  $$SELECT place_order(tests.id('r_burger'), tests.id('addr1'),
      jsonb_build_array(jsonb_build_object('menu_item_id', tests.id('m_fries'), 'quantity', 1)), 'cash')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'order from a restaurant that is not approved',
  $$SELECT place_order(tests.id('r_pending'), tests.id('addr1'), '[]'::jsonb, 'cash')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'order with an unknown promo code',
  $$SELECT place_order(tests.id('r_burger'), tests.id('addr1'),
      jsonb_build_array(jsonb_build_object('menu_item_id', tests.id('m_burger'), 'quantity', 2)), 'cash', 'FREEFOOD')$$);
SELECT tests.as_user(tests.id('owner1'), 'blocked', 'restaurant owner account places an order',
  $$SELECT place_order(tests.id('r_burger'), tests.id('addr1'),
      jsonb_build_array(jsonb_build_object('menu_item_id', tests.id('m_burger'), 'quantity', 2)), 'cash')$$);
SELECT tests.as_user(NULL, 'blocked', 'anonymous places an order',
  $$SELECT place_order(tests.id('r_burger'), tests.id('addr1'),
      jsonb_build_array(jsonb_build_object('menu_item_id', tests.id('m_burger'), 'quantity', 2)), 'cash')$$);

UPDATE restaurants SET is_open = FALSE WHERE id = tests.id('r_pizza');
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'order from a closed restaurant',
  $$SELECT place_order(tests.id('r_pizza'), tests.id('addr1'),
      jsonb_build_array(jsonb_build_object('menu_item_id', tests.id('m_pizza'), 'quantity', 2)), 'cash')$$);
UPDATE restaurants SET is_open = TRUE WHERE id = tests.id('r_pizza');

SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer adds a line to an existing order',
  $$INSERT INTO order_items (order_id, menu_item_id, name, quantity, unit_price, total_price) VALUES (tests.id('o1'), tests.id('m_burger'), 'x', 1, 0, 0)$$);

-- ── Promo codes ──────────────────────────────────────────
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer lists all promo codes',
  $$SELECT 1 FROM promo_codes$$);
SELECT tests.as_user(NULL, 'blocked', 'anonymous lists all promo codes',
  $$SELECT 1 FROM promo_codes$$);
SELECT tests.as_user(tests.id('cust1'), 'ok', 'customer checks one promo code',
  $$SELECT validate_promo('flat5off', 30)$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'promo check below the minimum order',
  $$SELECT validate_promo('FLAT5OFF', 10)$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'promo check with an unknown code',
  $$SELECT validate_promo('NOPE', 100)$$);
SELECT tests.as_user(NULL, 'blocked', 'anonymous checks a promo code',
  $$SELECT validate_promo('FLAT5OFF', 30)$$);

-- ── Order life cycle ─────────────────────────────────────
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer lowers the total of own order',
  $$UPDATE orders SET total_amount = 0.01 WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer marks own order as paid',
  $$UPDATE orders SET payment_status = 'succeeded' WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer marks own order delivered',
  $$UPDATE orders SET status = 'delivered' WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer accepts own order for the restaurant',
  $$UPDATE orders SET status = 'accepted' WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('cust2'), 'blocked', 'customer cancels another customer''s order',
  $$UPDATE orders SET status = 'cancelled' WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('cust2'), 'blocked', 'customer reads another customer''s order',
  $$SELECT 1 FROM orders WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('owner1'), 'blocked', 'owner of another restaurant accepts the order',
  $$UPDATE orders SET status = 'accepted' WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('burger'), 'blocked', 'restaurant jumps from pending straight to ready',
  $$UPDATE orders SET status = 'ready' WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('burger'), 'blocked', 'restaurant raises the order total',
  $$UPDATE orders SET total_amount = 500 WHERE id = tests.id('o1')$$);

SELECT tests.as_user(tests.id('burger'), 'ok', 'restaurant accepts the order',
  $$UPDATE orders SET status = 'accepted', accepted_at = '2001-01-01' WHERE id = tests.id('o1')$$);
SELECT tests.check('…accepted_at is stamped by the server, not the client',
  (SELECT accepted_at > NOW() - INTERVAL '1 hour' FROM orders WHERE id = tests.id('o1')));
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer cancels after the restaurant accepted',
  $$UPDATE orders SET status = 'cancelled' WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('burger'), 'ok', 'restaurant starts preparing',
  $$UPDATE orders SET status = 'preparing' WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('rider1'), 'blocked', 'rider sees an order that is not ready yet',
  $$SELECT 1 FROM orders WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('burger'), 'ok', 'restaurant marks the order ready',
  $$UPDATE orders SET status = 'ready' WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('burger'), 'blocked', 'restaurant marks the order delivered',
  $$UPDATE orders SET status = 'delivered' WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('burger'), 'blocked', 'restaurant assigns a rider of its choice',
  $$UPDATE orders SET rider_id = tests.id('rider2') WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer assigns a rider',
  $$UPDATE orders SET rider_id = tests.id('rider1') WHERE id = tests.id('o1')$$);

-- Second order also made ready, to test "one delivery at a time".
SELECT tests.as_user(tests.id('burger'), 'ok', 'restaurant accepts the second order',
  $$UPDATE orders SET status = 'accepted' WHERE id = tests.id('o2')$$);
SELECT tests.as_user(tests.id('burger'), 'ok', 'restaurant prepares the second order',
  $$UPDATE orders SET status = 'preparing' WHERE id = tests.id('o2')$$);
SELECT tests.as_user(tests.id('burger'), 'ok', 'restaurant marks the second order ready',
  $$UPDATE orders SET status = 'ready' WHERE id = tests.id('o2')$$);

-- ── Riders and deliveries ────────────────────────────────
SELECT tests.as_user(tests.id('rider2'), 'blocked', 'unverified rider sees available deliveries',
  $$SELECT 1 FROM orders WHERE status = 'ready'$$);
SELECT tests.as_user(tests.id('rider2'), 'blocked', 'unverified rider reads delivery addresses',
  $$SELECT 1 FROM delivery_addresses$$);
SELECT tests.as_user(tests.id('rider2'), 'blocked', 'unverified rider claims a delivery',
  $$UPDATE orders SET rider_id = tests.id('rider2') WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('cust2'), 'blocked', 'customer claims a delivery as if a rider',
  $$UPDATE orders SET rider_id = tests.id('cust2') WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('rider1'), 'ok', 'verified rider sees available deliveries',
  $$SELECT 1 FROM orders WHERE status = 'ready' AND rider_id IS NULL$$);
SELECT tests.as_user(tests.id('rider1'), 'ok', 'verified rider reads the address of an available delivery',
  $$SELECT 1 FROM delivery_addresses WHERE id = tests.id('addr1')$$);
SELECT tests.as_user(tests.id('rider1'), 'blocked', 'rider claims a delivery in another rider''s name',
  $$UPDATE orders SET rider_id = tests.id('rider2') WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('rider1'), 'blocked', 'rider claims and changes the payout in one update',
  $$UPDATE orders SET rider_id = tests.id('rider1'), rider_payout = 500 WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('rider1'), 'ok', 'verified rider claims a delivery',
  $$UPDATE orders SET rider_id = tests.id('rider1') WHERE id = tests.id('o1')$$);
SELECT tests.check('…the customer is told a rider was assigned',
  EXISTS (SELECT 1 FROM notifications WHERE user_id = tests.id('cust1') AND type = 'rider_assigned'));
SELECT tests.as_user(tests.id('rider1'), 'blocked', 'rider claims a second delivery while one is active',
  $$UPDATE orders SET rider_id = tests.id('rider1') WHERE id = tests.id('o2')$$);
SELECT tests.as_user(tests.id('rider1'), 'blocked', 'rider marks delivered without picking up',
  $$UPDATE orders SET status = 'delivered' WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('rider1'), 'blocked', 'rider hands the delivery to another rider',
  $$UPDATE orders SET rider_id = tests.id('rider2') WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('rider1'), 'ok', 'rider marks picked up',
  $$UPDATE orders SET status = 'picked_up' WHERE id = tests.id('o1')$$);

-- Live location while the delivery is on the way
SELECT tests.as_user(tests.id('rider1'), 'ok', 'rider publishes own location',
  $$INSERT INTO rider_locations (rider_id, latitude, longitude) VALUES (tests.id('rider1'), 37.78, -122.40)
    ON CONFLICT (rider_id) DO UPDATE SET latitude = EXCLUDED.latitude, longitude = EXCLUDED.longitude$$);
SELECT tests.as_user(tests.id('rider2'), 'blocked', 'rider publishes a location for another rider',
  $$INSERT INTO rider_locations (rider_id, latitude, longitude) VALUES (tests.id('rider1'), 0, 0)
    ON CONFLICT (rider_id) DO UPDATE SET latitude = 0$$);
SELECT tests.as_user(tests.id('cust1'), 'ok', 'customer sees the location of the rider on their order',
  $$SELECT 1 FROM rider_locations WHERE rider_id = tests.id('rider1')$$);
SELECT tests.as_user(tests.id('burger'), 'ok', 'restaurant sees the location of the rider on its order',
  $$SELECT 1 FROM rider_locations WHERE rider_id = tests.id('rider1')$$);
SELECT tests.as_user(tests.id('cust2'), 'blocked', 'unrelated customer tracks the rider',
  $$SELECT 1 FROM rider_locations$$);
SELECT tests.as_user(tests.id('rider2'), 'blocked', 'another rider tracks the rider',
  $$SELECT 1 FROM rider_locations WHERE rider_id = tests.id('rider1')$$);

-- Chat on the order
SELECT tests.as_user(tests.id('cust1'), 'ok', 'customer sends a chat message on own order',
  $$INSERT INTO order_messages (order_id, sender_id, message) VALUES (tests.id('o1'), tests.id('cust1'), 'Gate code 1234')$$);
SELECT tests.as_user(tests.id('rider1'), 'ok', 'assigned rider replies',
  $$INSERT INTO order_messages (order_id, sender_id, message) VALUES (tests.id('o1'), tests.id('rider1'), 'On my way')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer sends a message pretending to be the rider',
  $$INSERT INTO order_messages (order_id, sender_id, message) VALUES (tests.id('o1'), tests.id('rider1'), 'fake')$$);
SELECT tests.as_user(tests.id('cust2'), 'blocked', 'outsider writes into the chat',
  $$INSERT INTO order_messages (order_id, sender_id, message) VALUES (tests.id('o1'), tests.id('cust2'), 'hi')$$);
SELECT tests.as_user(tests.id('cust2'), 'blocked', 'outsider reads the chat',
  $$SELECT 1 FROM order_messages WHERE order_id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('rider2'), 'blocked', 'another rider reads the chat',
  $$SELECT 1 FROM order_messages WHERE order_id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('burger'), 'ok', 'restaurant reads the chat of its order',
  $$SELECT 1 FROM order_messages WHERE order_id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'empty chat message',
  $$INSERT INTO order_messages (order_id, sender_id, message) VALUES (tests.id('o1'), tests.id('cust1'), '')$$);

-- Reports
SELECT tests.as_user(tests.id('cust1'), 'ok', 'customer reports the conversation on own order',
  $$INSERT INTO reports (order_id, reported_user_id, reason) VALUES (tests.id('o1'), tests.id('rider1'), 'Rude message')$$);
SELECT tests.as_user(tests.id('cust2'), 'blocked', 'outsider files a report on someone else''s order',
  $$INSERT INTO reports (order_id, reported_user_id, reason) VALUES (tests.id('o1'), tests.id('rider1'), 'spam report')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'report filed in another user''s name',
  $$INSERT INTO reports (reporter_id, order_id, reason) VALUES (tests.id('cust2'), tests.id('o1'), 'framed')$$);
SELECT tests.as_user(tests.id('rider1'), 'blocked', 'reported user reads the report',
  $$SELECT 1 FROM reports$$);
SELECT tests.as_user(tests.id('admin'), 'ok', 'admin reads reports',
  $$SELECT 1 FROM reports$$);
SELECT tests.as_user(tests.id('admin'), 'ok', 'admin resolves a report',
  $$UPDATE reports SET status = 'reviewed'$$);

-- Deliver
SELECT tests.as_user(tests.id('rider1'), 'blocked', 'rider sets own payout',
  $$UPDATE orders SET rider_payout = 999 WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('rider1'), 'ok', 'rider marks delivered',
  $$UPDATE orders SET status = 'delivered' WHERE id = tests.id('o1')$$);
SELECT tests.check('…payout is computed by the server (base 2.00 + distance), delivered_at stamped',
  (SELECT rider_payout > 2 AND rider_payout < 10 AND delivered_at IS NOT NULL FROM orders WHERE id = tests.id('o1')));
SELECT tests.check('…the rider''s delivery count went from 0 to 1',
  (SELECT total_deliveries = 1 FROM riders WHERE id = tests.id('rider1')));
SELECT tests.check('…the customer got a notification for every step',
  (SELECT COUNT(*) = 6 FROM notifications WHERE user_id = tests.id('cust1') AND data->>'orderId' = tests.id('o1')::TEXT));
SELECT tests.as_user(tests.id('rider1'), 'blocked', 'rider re-opens a delivered order',
  $$UPDATE orders SET status = 'picked_up' WHERE id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer tracks the rider after delivery',
  $$SELECT 1 FROM rider_locations WHERE rider_id = tests.id('rider1')$$);
SELECT tests.as_user(tests.id('rider1'), 'blocked', 'rider reads the customer''s address after delivery',
  $$SELECT 1 FROM delivery_addresses WHERE id = tests.id('addr1')$$);
SELECT tests.as_user(tests.id('rider1'), 'ok', 'rider claims the next delivery after finishing',
  $$UPDATE orders SET rider_id = tests.id('rider1') WHERE id = tests.id('o2')$$);

-- ── Notifications ────────────────────────────────────────
SELECT tests.as_user(tests.id('cust2'), 'blocked', 'user sends a notification to another user',
  $$INSERT INTO notifications (user_id, type, title, body) VALUES (tests.id('cust1'), 'system', 'You won', 'Send your password')$$);
SELECT tests.as_user(NULL, 'blocked', 'anonymous sends a notification',
  $$INSERT INTO notifications (user_id, type, title, body) VALUES (tests.id('cust1'), 'system', 'x', 'y')$$);
SELECT tests.as_user(tests.id('cust2'), 'blocked', 'user reads another user''s notifications',
  $$SELECT 1 FROM notifications WHERE user_id = tests.id('cust1')$$);
SELECT tests.as_user(tests.id('cust1'), 'ok', 'user reads own notifications',
  $$SELECT 1 FROM notifications WHERE user_id = tests.id('cust1')$$);
SELECT tests.as_user(tests.id('cust1'), 'ok', 'user marks own notifications read',
  $$UPDATE notifications SET is_read = TRUE WHERE user_id = tests.id('cust1')$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'user moves a notification to another user',
  $$UPDATE notifications SET user_id = tests.id('cust2') WHERE user_id = tests.id('cust1')$$);

-- ── Reviews ──────────────────────────────────────────────
SELECT tests.as_user(tests.id('cust2'), 'blocked', 'review for an order that is not delivered',
  $$INSERT INTO reviews (order_id, customer_id, restaurant_id, food_rating, overall_rating) VALUES (tests.id('o2'), tests.id('cust2'), tests.id('r_burger'), 1, 1)$$);
SELECT tests.as_user(tests.id('cust2'), 'blocked', 'review for another customer''s order',
  $$INSERT INTO reviews (order_id, customer_id, restaurant_id, food_rating, overall_rating) VALUES (tests.id('o1'), tests.id('cust2'), tests.id('r_burger'), 1, 1)$$);
SELECT tests.as_user(tests.id('cust1'), 'ok', 'customer reviews own delivered order (naming a different restaurant)',
  $$INSERT INTO reviews (order_id, customer_id, restaurant_id, food_rating, delivery_rating, overall_rating, comment, helpful_count) VALUES (tests.id('o1'), tests.id('cust1'), tests.id('r_pizza'), 4, 5, 4, 'Good', 900)$$);
SELECT tests.check('…the review is attached to the restaurant of the order, helpful_count reset',
  (SELECT restaurant_id = tests.id('r_burger') AND helpful_count = 0 FROM reviews WHERE order_id = tests.id('o1')));
SELECT tests.check('…the restaurant rating is recalculated (was never updated before)',
  (SELECT avg_rating = 4 AND total_reviews = 1 FROM restaurants WHERE id = tests.id('r_burger')));
SELECT tests.check('…the other restaurant''s rating is untouched',
  (SELECT avg_rating = 4.5 AND total_reviews = 210 FROM restaurants WHERE id = tests.id('r_pizza')));
SELECT tests.check('…the rider rating is recalculated from the delivery rating',
  (SELECT avg_rating = 5 FROM riders WHERE id = tests.id('rider1')));
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'second review for the same order',
  $$INSERT INTO reviews (order_id, customer_id, restaurant_id, food_rating, overall_rating) VALUES (tests.id('o1'), tests.id('cust1'), tests.id('r_burger'), 1, 1)$$);
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer moves own review to another restaurant',
  $$UPDATE reviews SET restaurant_id = tests.id('r_pizza') WHERE order_id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('cust1'), 'ok', 'customer edits the comment of own review',
  $$UPDATE reviews SET comment = 'Very good', overall_rating = 5 WHERE order_id = tests.id('o1')$$);
SELECT tests.as_user(tests.id('burger'), 'blocked', 'restaurant edits a review about itself',
  $$UPDATE reviews SET overall_rating = 5, comment = 'Best ever' WHERE order_id = tests.id('o1')$$);

-- ── Payments and settings ────────────────────────────────
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'customer records a payment as succeeded',
  $$INSERT INTO payments (order_id, user_id, amount, method, status) VALUES (tests.id('o1'), tests.id('cust1'), 24.64, 'card', 'succeeded')$$);
SELECT tests.as_user(NULL, 'blocked', 'anonymous reads platform settings',
  $$SELECT 1 FROM platform_settings$$);
SELECT tests.as_user(tests.id('rider1'), 'ok', 'rider reads payout rates',
  $$SELECT 1 FROM platform_settings$$);
SELECT tests.as_user(tests.id('rider1'), 'blocked', 'rider raises the payout rate',
  $$UPDATE platform_settings SET rider_base_pay = 100$$);
SELECT tests.as_user(tests.id('admin'), 'ok', 'admin changes the commission',
  $$UPDATE platform_settings SET platform_commission = 12 WHERE id = 1$$);
SELECT tests.as_user(tests.id('admin'), 'blocked', 'admin sets a commission above 100%',
  $$UPDATE platform_settings SET platform_commission = 150 WHERE id = 1$$);

-- ── Admin ────────────────────────────────────────────────
SELECT tests.as_user(tests.id('evil'), 'blocked', 'the "role=admin" sign-up reads all orders',
  $$SELECT 1 FROM orders$$);
SELECT tests.as_user(tests.id('admin'), 'ok', 'admin reads all orders',
  $$SELECT 1 FROM orders$$);
SELECT tests.as_user(tests.id('admin'), 'ok', 'admin cancels an order and marks it refunded',
  $$UPDATE orders SET status = 'cancelled', payment_status = 'refunded', cancellation_reason = 'Cancelled by admin' WHERE id = tests.id('o2')$$);

-- ── Customer cancel ──────────────────────────────────────
SELECT tests.as_user(tests.id('cust2'), 'ok', 'customer places a new order',
  $$SELECT place_order(tests.id('r_burger'), tests.id('addr2'),
      jsonb_build_array(jsonb_build_object('menu_item_id', tests.id('m_burger'), 'quantity', 2)), 'cash')$$);
INSERT INTO tests.ids SELECT 'o3', id FROM orders WHERE customer_id = tests.id('cust2') ORDER BY created_at DESC LIMIT 1;
SELECT tests.as_user(tests.id('cust2'), 'blocked', 'account deletion while an order is in progress',
  $$SELECT delete_my_account()$$);
SELECT tests.as_user(tests.id('cust2'), 'ok', 'customer cancels own pending order',
  $$UPDATE orders SET status = 'cancelled', cancellation_reason = 'Changed my mind' WHERE id = tests.id('o3')$$);

-- ── Account deletion ─────────────────────────────────────
SELECT tests.as_user(NULL, 'blocked', 'anonymous calls delete_my_account',
  $$SELECT delete_my_account()$$);
SELECT tests.as_user(tests.id('admin'), 'blocked', 'admin deletes own account from the app',
  $$SELECT delete_my_account()$$);

SELECT tests.as_user(tests.id('cust3'), 'ok', 'user with no orders deletes account',
  $$SELECT delete_my_account()$$);
SELECT tests.check('…the account is gone completely',
  NOT EXISTS (SELECT 1 FROM auth.users WHERE id = tests.id('cust3'))
  AND NOT EXISTS (SELECT 1 FROM users WHERE id = tests.id('cust3')));

SELECT tests.as_user(tests.id('owner2'), 'ok', 'owner with no orders deletes account',
  $$SELECT delete_my_account()$$);
SELECT tests.check('…and the restaurant goes with it',
  NOT EXISTS (SELECT 1 FROM restaurants WHERE id = tests.id('r_pending')));

SELECT tests.as_user(tests.id('cust1'), 'ok', 'user with order history deletes account',
  $$SELECT delete_my_account()$$);
SELECT tests.check('…personal data is erased and the login is disabled',
  (SELECT full_name = 'Deleted user' AND phone IS NULL AND NOT is_active AND email LIKE 'deleted-%@deleted.invalid' FROM users WHERE id = tests.id('cust1'))
  AND (SELECT encrypted_password = '' AND email LIKE 'deleted-%' AND banned_until = 'infinity' FROM auth.users WHERE id = tests.id('cust1'))
  AND NOT EXISTS (SELECT 1 FROM delivery_addresses WHERE user_id = tests.id('cust1'))
  AND NOT EXISTS (SELECT 1 FROM order_messages WHERE sender_id = tests.id('cust1'))
  AND NOT EXISTS (SELECT 1 FROM notifications WHERE user_id = tests.id('cust1')));
SELECT tests.check('…the order stays for the restaurant and the rider, amounts intact',
  (SELECT status = 'delivered' AND total_amount = 24.64 AND rider_id = tests.id('rider1') AND delivery_address_id IS NULL FROM orders WHERE id = tests.id('o1')));
SELECT tests.as_user(tests.id('cust1'), 'blocked', 'deleted (deactivated) account places an order',
  $$SELECT place_order(tests.id('r_burger'), tests.id('addr1'),
      jsonb_build_array(jsonb_build_object('menu_item_id', tests.id('m_burger'), 'quantity', 2)), 'cash')$$);

-- ── Report ───────────────────────────────────────────────
\pset tuples_only off
\pset format aligned
SELECT n, expected, label, detail FROM tests.results WHERE NOT passed ORDER BY n;

\pset tuples_only on
SELECT COUNT(*) FILTER (WHERE passed) || ' passed, ' || COUNT(*) FILTER (WHERE NOT passed) || ' failed, of ' || COUNT(*) || ' checks ('
       || COUNT(*) FILTER (WHERE expected = 'ok') || ' allowed actions, '
       || COUNT(*) FILTER (WHERE expected = 'blocked') || ' blocked actions, '
       || COUNT(*) FILTER (WHERE expected = 'true') || ' state checks)'
FROM tests.results;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM tests.results WHERE NOT passed) THEN
    RAISE EXCEPTION 'behaviour tests failed';
  END IF;
END $$;
