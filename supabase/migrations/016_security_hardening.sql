-- ============================================================
-- FoodoraX — Security hardening
-- Run ONCE in the Supabase SQL Editor, after 001–015. Safe to re-run.
--
-- Before this migration the database trusted the client for almost
-- everything that matters: a user could sign up as admin, change their
-- own role, verify their own restaurant or rider profile, choose the
-- price of an order, mark it delivered, and send notifications to
-- anyone. Each section below closes one of those holes and says how.
--
-- Rule used throughout: a "guard" trigger lets a write through unchanged
-- when it comes from trusted code (the SQL editor, the service role, a
-- SECURITY DEFINER function, or an admin). Writes that arrive straight
-- from the app, as the `authenticated` or `anon` role, are checked.
-- ============================================================

BEGIN;

-- ─────────────────────────────────────────────────────────
-- 0. Helpers
-- ─────────────────────────────────────────────────────────

-- SECURITY DEFINER functions without a pinned search_path can be tricked
-- into calling an object of the same name in another schema.
ALTER FUNCTION public.get_user_role()          SET search_path = public, pg_temp;
ALTER FUNCTION public.is_admin()               SET search_path = public, pg_temp;
ALTER FUNCTION public.update_rider_rating()    SET search_path = public, pg_temp;
ALTER FUNCTION public.bump_rider_deliveries()  SET search_path = public, pg_temp;

-- TRUE when the current statement does not come straight from the app.
-- Must stay SECURITY INVOKER: it reads current_user, which is `postgres`
-- inside a SECURITY DEFINER function and `authenticated` for API calls.
CREATE OR REPLACE FUNCTION public.is_privileged()
RETURNS BOOLEAN
LANGUAGE sql STABLE
SET search_path = public, pg_temp
AS $$
  SELECT current_user NOT IN ('anon', 'authenticated') OR public.is_admin();
$$;

CREATE OR REPLACE FUNCTION public.is_verified_rider()
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1 FROM riders r JOIN users u ON u.id = r.id
    WHERE r.id = auth.uid() AND r.is_verified AND u.role = 'rider' AND u.is_active
  );
$$;

-- ─────────────────────────────────────────────────────────
-- 1. Users: nobody chooses their own role
--
-- Closed: (a) sign-up copied `role` from client metadata, so a sign-up
-- request with role=admin created an admin; (b) the update policy had
-- no column limit, so `update users set role = 'admin'` worked.
-- ─────────────────────────────────────────────────────────

-- Sign-up trigger. Only the three public roles are accepted. The rider
-- profile and the restaurant are created here, from metadata, so they
-- exist even when email confirmation is on and the app has no session
-- yet (before, those details were silently lost).
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  meta JSONB := COALESCE(NEW.raw_user_meta_data, '{}'::jsonb);
  v_role user_role;
  v_restaurant_id UUID;
BEGIN
  v_role := CASE meta->>'role'
    WHEN 'restaurant_owner' THEN 'restaurant_owner'::user_role
    WHEN 'rider'            THEN 'rider'::user_role
    ELSE 'customer'::user_role
  END;

  INSERT INTO public.users (id, email, full_name, phone, role)
  VALUES (
    NEW.id,
    NEW.email,
    LEFT(COALESCE(NULLIF(TRIM(meta->>'full_name'), ''), 'User'), 120),
    LEFT(NULLIF(TRIM(meta->>'phone'), ''), 32),
    v_role
  )
  ON CONFLICT (id) DO NOTHING;

  IF v_role = 'rider' THEN
    INSERT INTO public.riders (id, vehicle_type, vehicle_number, license_number, is_verified)
    VALUES (
      NEW.id,
      LEFT(COALESCE(NULLIF(TRIM(meta->>'vehicle_type'), ''), 'motorcycle'), 40),
      LEFT(NULLIF(TRIM(meta->>'vehicle_number'), ''), 40),
      LEFT(NULLIF(TRIM(meta->>'license_number'), ''), 40),
      FALSE
    )
    ON CONFLICT (id) DO NOTHING;
  END IF;

  IF v_role = 'restaurant_owner'
     AND NULLIF(TRIM(meta->>'restaurant_name'), '') IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.restaurants WHERE owner_id = NEW.id) THEN
    INSERT INTO public.restaurants (owner_id, name, cuisine_type, address, city, is_open, is_verified)
    VALUES (
      NEW.id,
      LEFT(TRIM(meta->>'restaurant_name'), 120),
      ARRAY(
        SELECT LEFT(TRIM(c), 40)
        FROM unnest(string_to_array(COALESCE(meta->>'restaurant_cuisine', ''), ',')) AS c
        WHERE TRIM(c) <> ''
        LIMIT 8
      ),
      LEFT(COALESCE(NULLIF(TRIM(meta->>'restaurant_address'), ''), 'Address not set'), 200),
      LEFT(COALESCE(NULLIF(TRIM(meta->>'restaurant_city'), ''), 'City not set'), 80),
      TRUE,
      FALSE
    )
    RETURNING id INTO v_restaurant_id;

    INSERT INTO public.menu_categories (restaurant_id, name, sort_order)
    VALUES (v_restaurant_id, 'Main Menu', 0);
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.guard_users()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF public.is_privileged() THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW.role = 'admin' THEN
      NEW.role := 'customer';
    END IF;
    NEW.is_active := TRUE;
    RETURN NEW;
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.role IS DISTINCT FROM OLD.role
     OR NEW.is_active IS DISTINCT FROM OLD.is_active
     OR NEW.email IS DISTINCT FROM OLD.email
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'You cannot change id, role, email or account status.'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_users ON users;
CREATE TRIGGER trg_guard_users
  BEFORE INSERT OR UPDATE ON users
  FOR EACH ROW EXECUTE FUNCTION public.guard_users();

DROP POLICY IF EXISTS "users_update_own" ON users;
CREATE POLICY "users_update_own" ON users FOR UPDATE
  USING (id = auth.uid()) WITH CHECK (id = auth.uid());

ALTER TABLE users DROP CONSTRAINT IF EXISTS users_full_name_len;
ALTER TABLE users ADD CONSTRAINT users_full_name_len
  CHECK (char_length(full_name) BETWEEN 1 AND 120) NOT VALID;

-- ─────────────────────────────────────────────────────────
-- 2. Restaurants: owners cannot approve or promote themselves
--
-- Closed: an owner could set is_verified / is_featured / avg_rating on
-- insert or update, or hand the restaurant to another owner_id.
-- ─────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.guard_restaurants()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF public.is_privileged() THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    NEW.is_verified   := FALSE;
    NEW.is_featured   := FALSE;
    NEW.avg_rating    := 0;
    NEW.total_reviews := 0;
    RETURN NEW;
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.owner_id IS DISTINCT FROM OLD.owner_id
     OR NEW.is_verified IS DISTINCT FROM OLD.is_verified
     OR NEW.is_featured IS DISTINCT FROM OLD.is_featured
     OR NEW.avg_rating IS DISTINCT FROM OLD.avg_rating
     OR NEW.total_reviews IS DISTINCT FROM OLD.total_reviews THEN
    RAISE EXCEPTION 'Only an admin can change approval, featured status, ratings or ownership.'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_restaurants ON restaurants;
CREATE TRIGGER trg_guard_restaurants
  BEFORE INSERT OR UPDATE ON restaurants
  FOR EACH ROW EXECUTE FUNCTION public.guard_restaurants();

-- Two overlapping update policies existed (002 and 006). Keep one.
DROP POLICY IF EXISTS "Owners can update their restaurant" ON restaurants;
DROP POLICY IF EXISTS "Admin can update any restaurant" ON restaurants;
CREATE POLICY "Owners can update their restaurant" ON restaurants FOR UPDATE
  USING (owner_id = auth.uid() OR is_admin())
  WITH CHECK (owner_id = auth.uid() OR is_admin());

ALTER TABLE restaurants DROP CONSTRAINT IF EXISTS restaurants_money_non_negative;
ALTER TABLE restaurants ADD CONSTRAINT restaurants_money_non_negative
  CHECK (delivery_fee >= 0 AND min_order >= 0) NOT VALID;

-- ─────────────────────────────────────────────────────────
-- 3. Riders: riders cannot verify themselves or edit their stats
--
-- Closed: a rider could set is_verified, total_deliveries, avg_rating.
-- Also closed: the riders table (licence and vehicle numbers) was
-- readable by everyone, signed in or not.
-- ─────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.guard_riders()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF public.is_privileged() THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF public.get_user_role() IS DISTINCT FROM 'rider' THEN
      RAISE EXCEPTION 'Only rider accounts can have a rider profile.' USING ERRCODE = '42501';
    END IF;
    NEW.is_verified      := FALSE;
    NEW.status           := 'offline';
    NEW.total_deliveries := 0;
    NEW.avg_rating       := 0;
    NEW.earnings_today   := 0;
    RETURN NEW;
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.is_verified IS DISTINCT FROM OLD.is_verified
     OR NEW.total_deliveries IS DISTINCT FROM OLD.total_deliveries
     OR NEW.avg_rating IS DISTINCT FROM OLD.avg_rating
     OR NEW.earnings_today IS DISTINCT FROM OLD.earnings_today THEN
    RAISE EXCEPTION 'Only an admin can change verification or rider statistics.'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.status <> 'offline' AND NOT OLD.is_verified THEN
    RAISE EXCEPTION 'Your account must be verified by an admin before you can go online.'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_riders ON riders;
CREATE TRIGGER trg_guard_riders
  BEFORE INSERT OR UPDATE ON riders
  FOR EACH ROW EXECUTE FUNCTION public.guard_riders();

DROP POLICY IF EXISTS "Anyone can view verified riders" ON riders;
DROP POLICY IF EXISTS "Admin can view all riders" ON riders;
DROP POLICY IF EXISTS "Riders and admins can view rider profiles" ON riders;
CREATE POLICY "Riders and admins can view rider profiles" ON riders FOR SELECT
  USING (id = auth.uid() OR is_admin());

DROP POLICY IF EXISTS "Riders can update their own profile" ON riders;
DROP POLICY IF EXISTS "Admin can update any rider" ON riders;
CREATE POLICY "Riders can update their own profile" ON riders FOR UPDATE
  USING (id = auth.uid() OR is_admin())
  WITH CHECK (id = auth.uid() OR is_admin());

-- ─────────────────────────────────────────────────────────
-- 4. Orders: the server sets prices and decides who may move an order
--
-- Closed: the app inserted orders with client-computed totals, and the
-- update policy let any party rewrite any column. A customer could
-- order for $0, mark the order delivered, or set rider_payout. A rider
-- who was never verified could claim deliveries.
-- ─────────────────────────────────────────────────────────

-- 4a. Orders are created only through place_order().
DROP POLICY IF EXISTS "Customers can create orders" ON orders;
DROP POLICY IF EXISTS "System can insert order items" ON order_items;

ALTER TABLE orders DROP CONSTRAINT IF EXISTS orders_amounts_non_negative;
ALTER TABLE orders ADD CONSTRAINT orders_amounts_non_negative
  CHECK (subtotal >= 0 AND delivery_fee >= 0 AND tax_amount >= 0
         AND COALESCE(discount_amount, 0) >= 0 AND total_amount >= 0) NOT VALID;

-- Shared promo logic. Returns the discount for a code, or raises.
-- With p_lock the promo row is locked so two orders cannot both take
-- the last use.
CREATE OR REPLACE FUNCTION public.promo_discount(p_code TEXT, p_subtotal NUMERIC, p_lock BOOLEAN)
RETURNS NUMERIC
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_promo promo_codes%ROWTYPE;
  v_discount NUMERIC;
BEGIN
  IF p_lock THEN
    SELECT * INTO v_promo FROM promo_codes WHERE code = UPPER(TRIM(p_code)) FOR UPDATE;
  ELSE
    SELECT * INTO v_promo FROM promo_codes WHERE code = UPPER(TRIM(p_code));
  END IF;

  IF NOT FOUND OR NOT COALESCE(v_promo.is_active, FALSE) THEN
    RAISE EXCEPTION 'Invalid promo code' USING ERRCODE = 'P0001';
  END IF;
  IF v_promo.expires_at IS NOT NULL AND v_promo.expires_at < NOW() THEN
    RAISE EXCEPTION 'Promo code expired' USING ERRCODE = 'P0001';
  END IF;
  IF v_promo.usage_limit IS NOT NULL AND COALESCE(v_promo.used_count, 0) >= v_promo.usage_limit THEN
    RAISE EXCEPTION 'Promo code is no longer available' USING ERRCODE = 'P0001';
  END IF;
  IF p_subtotal < COALESCE(v_promo.min_order_value, 0) THEN
    RAISE EXCEPTION 'Minimum order of $% required', v_promo.min_order_value USING ERRCODE = 'P0001';
  END IF;
  IF EXISTS (
    SELECT 1 FROM orders
    WHERE customer_id = auth.uid() AND promo_code = v_promo.code AND status NOT IN ('cancelled', 'refunded')
  ) THEN
    RAISE EXCEPTION 'You have already used this promo code' USING ERRCODE = 'P0001';
  END IF;

  IF v_promo.discount_type = 'percentage' THEN
    v_discount := p_subtotal * v_promo.discount_value / 100;
    IF v_promo.max_discount IS NOT NULL THEN
      v_discount := LEAST(v_discount, v_promo.max_discount);
    END IF;
  ELSE
    v_discount := v_promo.discount_value;
  END IF;
  RETURN ROUND(GREATEST(LEAST(v_discount, p_subtotal), 0), 2);
END;
$$;

-- 4b. Promo codes were listable by anyone (`select * from promo_codes`).
-- The app now asks about one code at a time.
DROP POLICY IF EXISTS "Anyone can read active promo codes" ON promo_codes;

CREATE OR REPLACE FUNCTION public.validate_promo(p_code TEXT, p_subtotal NUMERIC)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_discount NUMERIC;
  v_promo promo_codes%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501';
  END IF;
  v_discount := public.promo_discount(p_code, p_subtotal, FALSE);
  SELECT * INTO v_promo FROM promo_codes WHERE code = UPPER(TRIM(p_code));
  RETURN jsonb_build_object(
    'code', v_promo.code,
    'description', v_promo.description,
    'discount_type', v_promo.discount_type,
    'discount_value', v_promo.discount_value,
    'max_discount', v_promo.max_discount,
    'min_order_value', v_promo.min_order_value,
    'discount', v_discount
  );
END;
$$;

-- 4c. place_order: the only way to create an order.
-- p_items is a JSON array: [{ "menu_item_id": "<uuid>", "quantity": 2 }, ...]
-- Prices, delivery fee, tax and discount are read from the database.
-- The tax rate must match TAX_RATE in src/config/constant.ts.
CREATE OR REPLACE FUNCTION public.place_order(
  p_restaurant_id UUID,
  p_delivery_address_id UUID,
  p_items JSONB,
  p_payment_method payment_method_type,
  p_promo_code TEXT DEFAULT NULL,
  p_special_instructions TEXT DEFAULT NULL
)
RETURNS orders
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  c_tax_rate CONSTANT NUMERIC := 0.05;
  v_uid UUID := auth.uid();
  v_restaurant restaurants%ROWTYPE;
  v_subtotal NUMERIC := 0;
  v_tax NUMERIC;
  v_discount NUMERIC := 0;
  v_promo_code TEXT := NULL;
  v_lines INT;
  v_found INT;
  v_order orders%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM users WHERE id = v_uid AND role = 'customer' AND is_active) THEN
    RAISE EXCEPTION 'Only customer accounts can place orders' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_restaurant FROM restaurants WHERE id = p_restaurant_id;
  IF NOT FOUND OR NOT v_restaurant.is_verified THEN
    RAISE EXCEPTION 'Restaurant not found' USING ERRCODE = 'P0001';
  END IF;
  IF NOT v_restaurant.is_open THEN
    RAISE EXCEPTION 'This restaurant is closed right now' USING ERRCODE = 'P0001';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM delivery_addresses WHERE id = p_delivery_address_id AND user_id = v_uid) THEN
    RAISE EXCEPTION 'Choose one of your saved delivery addresses' USING ERRCODE = 'P0001';
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' THEN
    RAISE EXCEPTION 'Your cart is empty' USING ERRCODE = 'P0001';
  END IF;

  -- One row per menu item; the same item sent twice is added up.
  CREATE TEMP TABLE _order_lines ON COMMIT DROP AS
    SELECT (l->>'menu_item_id')::UUID AS menu_item_id,
           SUM((l->>'quantity')::INT)::INT AS quantity
    FROM jsonb_array_elements(p_items) AS l
    GROUP BY 1;

  SELECT COUNT(*) INTO v_lines FROM _order_lines;
  IF v_lines = 0 THEN
    RAISE EXCEPTION 'Your cart is empty' USING ERRCODE = 'P0001';
  END IF;
  IF v_lines > 50 OR EXISTS (SELECT 1 FROM _order_lines WHERE quantity IS NULL OR quantity < 1 OR quantity > 99) THEN
    RAISE EXCEPTION 'Invalid quantity in cart' USING ERRCODE = 'P0001';
  END IF;

  SELECT COUNT(*), COALESCE(SUM(m.price * l.quantity), 0)
    INTO v_found, v_subtotal
  FROM _order_lines l
  JOIN menu_items m ON m.id = l.menu_item_id
  WHERE m.restaurant_id = p_restaurant_id AND m.is_available;

  IF v_found <> v_lines THEN
    RAISE EXCEPTION 'Some items in your cart are no longer available' USING ERRCODE = 'P0001';
  END IF;
  IF v_subtotal < COALESCE(v_restaurant.min_order, 0) THEN
    RAISE EXCEPTION 'Minimum order for this restaurant is $%', v_restaurant.min_order USING ERRCODE = 'P0001';
  END IF;

  IF NULLIF(TRIM(p_promo_code), '') IS NOT NULL THEN
    v_discount := public.promo_discount(p_promo_code, v_subtotal, TRUE);
    v_promo_code := UPPER(TRIM(p_promo_code));
    UPDATE promo_codes SET used_count = COALESCE(used_count, 0) + 1 WHERE code = v_promo_code;
  END IF;

  v_tax := ROUND(v_subtotal * c_tax_rate, 2);

  INSERT INTO orders (
    customer_id, restaurant_id, delivery_address_id, status,
    subtotal, delivery_fee, tax_amount, discount_amount, total_amount,
    promo_code, payment_method, payment_status, special_instructions,
    estimated_delivery_time
  ) VALUES (
    v_uid, p_restaurant_id, p_delivery_address_id, 'pending',
    v_subtotal, COALESCE(v_restaurant.delivery_fee, 0), v_tax, v_discount,
    GREATEST(v_subtotal + COALESCE(v_restaurant.delivery_fee, 0) + v_tax - v_discount, 0),
    v_promo_code, p_payment_method, 'pending', LEFT(NULLIF(TRIM(p_special_instructions), ''), 500),
    NOW() + make_interval(mins => COALESCE(v_restaurant.delivery_time, 30) + 15)
  )
  RETURNING * INTO v_order;

  INSERT INTO order_items (order_id, menu_item_id, name, quantity, unit_price, total_price)
  SELECT v_order.id, m.id, m.name, l.quantity, m.price, m.price * l.quantity
  FROM _order_lines l JOIN menu_items m ON m.id = l.menu_item_id;

  DROP TABLE _order_lines;
  RETURN v_order;
END;
$$;

-- 4d. Who may change what on an existing order.
CREATE OR REPLACE FUNCTION public.guard_order_update()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_is_customer BOOLEAN;
  v_is_owner BOOLEAN;
  v_is_rider BOOLEAN;
  v_allowed BOOLEAN := FALSE;
BEGIN
  IF public.is_privileged() THEN
    RETURN NEW;
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.order_number IS DISTINCT FROM OLD.order_number
     OR NEW.customer_id IS DISTINCT FROM OLD.customer_id
     OR NEW.restaurant_id IS DISTINCT FROM OLD.restaurant_id
     OR NEW.delivery_address_id IS DISTINCT FROM OLD.delivery_address_id
     OR NEW.subtotal IS DISTINCT FROM OLD.subtotal
     OR NEW.delivery_fee IS DISTINCT FROM OLD.delivery_fee
     OR NEW.tax_amount IS DISTINCT FROM OLD.tax_amount
     OR NEW.discount_amount IS DISTINCT FROM OLD.discount_amount
     OR NEW.total_amount IS DISTINCT FROM OLD.total_amount
     OR NEW.promo_code IS DISTINCT FROM OLD.promo_code
     OR NEW.payment_method IS DISTINCT FROM OLD.payment_method
     OR NEW.payment_status IS DISTINCT FROM OLD.payment_status
     OR NEW.rider_payout IS DISTINCT FROM OLD.rider_payout
     OR NEW.special_instructions IS DISTINCT FROM OLD.special_instructions
     OR NEW.estimated_delivery_time IS DISTINCT FROM OLD.estimated_delivery_time
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'Order details and amounts cannot be changed.' USING ERRCODE = '42501';
  END IF;

  -- Claiming: an unassigned, ready order can be taken by a verified
  -- rider who has no other delivery in progress. Nothing else may
  -- touch rider_id.
  IF NEW.rider_id IS DISTINCT FROM OLD.rider_id THEN
    IF NOT (OLD.rider_id IS NULL AND NEW.rider_id = v_uid AND OLD.status = 'ready') THEN
      RAISE EXCEPTION 'This delivery cannot be assigned that way.' USING ERRCODE = '42501';
    END IF;
    IF NOT public.is_verified_rider() THEN
      RAISE EXCEPTION 'Your account must be verified by an admin before you can accept deliveries.'
        USING ERRCODE = '42501';
    END IF;
    IF EXISTS (
      SELECT 1 FROM orders
      WHERE rider_id = v_uid AND status IN ('ready', 'picked_up') AND id <> OLD.id
    ) THEN
      RAISE EXCEPTION 'Finish your current delivery first.' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  -- Timestamps are stamped here, not taken from the client.
  NEW.accepted_at  := OLD.accepted_at;
  NEW.prepared_at  := OLD.prepared_at;
  NEW.picked_up_at := OLD.picked_up_at;
  NEW.delivered_at := OLD.delivered_at;
  NEW.cancelled_at := OLD.cancelled_at;

  IF NEW.status IS DISTINCT FROM OLD.status THEN
    v_is_customer := OLD.customer_id = v_uid;
    v_is_owner := EXISTS (SELECT 1 FROM restaurants WHERE id = OLD.restaurant_id AND owner_id = v_uid);
    v_is_rider := NEW.rider_id = v_uid;

    IF v_is_owner THEN
      v_allowed := (OLD.status, NEW.status) IN (
        ('pending', 'accepted'), ('accepted', 'preparing'), ('preparing', 'ready'),
        ('pending', 'cancelled'), ('accepted', 'cancelled'), ('preparing', 'cancelled')
      );
    END IF;
    IF NOT v_allowed AND v_is_customer THEN
      v_allowed := (OLD.status, NEW.status) IN (('pending', 'cancelled'));
    END IF;
    IF NOT v_allowed AND v_is_rider THEN
      v_allowed := (OLD.status, NEW.status) IN (('ready', 'picked_up'), ('picked_up', 'delivered'));
    END IF;

    IF NOT v_allowed THEN
      RAISE EXCEPTION 'You cannot move this order from "%" to "%".', OLD.status, NEW.status
        USING ERRCODE = '42501';
    END IF;

    CASE NEW.status
      WHEN 'accepted'  THEN NEW.accepted_at  := NOW();
      WHEN 'ready'     THEN NEW.prepared_at  := NOW();
      WHEN 'picked_up' THEN NEW.picked_up_at := NOW();
      WHEN 'delivered' THEN NEW.delivered_at := NOW();
      WHEN 'cancelled' THEN NEW.cancelled_at := NOW();
      ELSE NULL;
    END CASE;
  END IF;

  IF NEW.status <> 'cancelled' THEN
    NEW.cancellation_reason := OLD.cancellation_reason;
  ELSE
    NEW.cancellation_reason := LEFT(NEW.cancellation_reason, 300);
  END IF;

  RETURN NEW;
END;
$$;

-- Named trg_a_… so it runs before trg_compute_rider_payout: the payout
-- trigger may then set rider_payout after this guard has compared it.
DROP TRIGGER IF EXISTS trg_a_guard_order_update ON orders;
CREATE TRIGGER trg_a_guard_order_update
  BEFORE UPDATE ON orders
  FOR EACH ROW EXECUTE FUNCTION public.guard_order_update();

-- Only verified riders see the pool of unassigned deliveries and the
-- home addresses that go with them.
DROP POLICY IF EXISTS "Riders view available deliveries" ON orders;
CREATE POLICY "Riders view available deliveries" ON orders FOR SELECT
  USING (status = 'ready' AND rider_id IS NULL AND is_verified_rider());

DROP POLICY IF EXISTS "Riders claim available deliveries" ON orders;
CREATE POLICY "Riders claim available deliveries" ON orders FOR UPDATE
  USING (status = 'ready' AND rider_id IS NULL AND is_verified_rider())
  WITH CHECK (rider_id = auth.uid());

DROP POLICY IF EXISTS "Riders read order addresses" ON delivery_addresses;
CREATE POLICY "Riders read order addresses" ON delivery_addresses FOR SELECT
  USING (
    is_verified_rider() AND EXISTS (
      SELECT 1 FROM orders o
      WHERE o.delivery_address_id = delivery_addresses.id
        AND (
          (o.rider_id = auth.uid() AND o.status IN ('ready', 'picked_up'))
          OR (o.status = 'ready' AND o.rider_id IS NULL)
        )
    )
  );

-- ─────────────────────────────────────────────────────────
-- 5. Notifications are written by the database, not by clients
--
-- Closed: the insert policy was WITH CHECK (TRUE), so anyone, signed in
-- or not, could put a notification with any text in any user's inbox.
-- ─────────────────────────────────────────────────────────
DROP POLICY IF EXISTS "System can create notifications" ON notifications;

DROP POLICY IF EXISTS "Users can update their own notifications" ON notifications;
CREATE POLICY "Users can update their own notifications" ON notifications FOR UPDATE
  USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

CREATE OR REPLACE FUNCTION public.notify_order_events()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_type notification_type;
  v_title TEXT;
  v_body TEXT;
  v_owner UUID;
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT owner_id INTO v_owner FROM restaurants WHERE id = NEW.restaurant_id;
    IF v_owner IS NOT NULL THEN
      INSERT INTO notifications (user_id, type, title, body, data, sent_at)
      VALUES (v_owner, 'system', 'New Order',
              'You have a new order #' || NEW.order_number || '.',
              jsonb_build_object('orderId', NEW.id), NOW());
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.rider_id IS NULL AND NEW.rider_id IS NOT NULL THEN
    INSERT INTO notifications (user_id, type, title, body, data, sent_at)
    VALUES (NEW.customer_id, 'rider_assigned', 'Rider Assigned',
            'A rider is heading to pick up order #' || NEW.order_number || '.',
            jsonb_build_object('orderId', NEW.id), NOW());
  END IF;

  IF NEW.status IS DISTINCT FROM OLD.status THEN
    CASE NEW.status
      WHEN 'accepted'  THEN v_type := 'order_accepted';  v_title := 'Order Accepted';   v_body := 'The restaurant accepted your order.';
      WHEN 'preparing' THEN v_type := 'order_preparing'; v_title := 'Preparing';        v_body := 'Your food is being prepared.';
      WHEN 'ready'     THEN v_type := 'order_ready';     v_title := 'Ready for Pickup'; v_body := 'Your order is ready and waiting for a rider.';
      WHEN 'picked_up' THEN v_type := 'rider_nearby';    v_title := 'On the Way';       v_body := 'Your rider has picked up your order.';
      WHEN 'delivered' THEN v_type := 'order_delivered'; v_title := 'Delivered';        v_body := 'Your order has been delivered. Enjoy!';
      WHEN 'cancelled' THEN v_type := 'order_cancelled'; v_title := 'Order Cancelled';  v_body := 'Your order was cancelled.';
      ELSE v_type := NULL;
    END CASE;

    IF v_type IS NOT NULL THEN
      INSERT INTO notifications (user_id, type, title, body, data, sent_at)
      VALUES (NEW.customer_id, v_type, v_title,
              v_body || ' (Order #' || NEW.order_number || ')',
              jsonb_build_object('orderId', NEW.id), NOW());
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_notify_order_events ON orders;
CREATE TRIGGER trg_notify_order_events
  AFTER INSERT OR UPDATE ON orders
  FOR EACH ROW EXECUTE FUNCTION public.notify_order_events();

CREATE INDEX IF NOT EXISTS idx_notifications_user_created ON notifications(user_id, created_at DESC);

-- ─────────────────────────────────────────────────────────
-- 6. Payments: clients cannot write payment records
--
-- Closed: any user could insert a row saying any order was paid.
-- Payment rows must come from a server (service role) only.
-- ─────────────────────────────────────────────────────────
DROP POLICY IF EXISTS "System can create payments" ON payments;

-- ─────────────────────────────────────────────────────────
-- 7. Rider locations: only the people on the delivery can see them
--
-- Closed: every signed-in user could read every rider's live position.
-- ─────────────────────────────────────────────────────────
DROP POLICY IF EXISTS "Authenticated users can view rider locations" ON rider_locations;
DROP POLICY IF EXISTS "Order parties can view rider location" ON rider_locations;
CREATE POLICY "Order parties can view rider location" ON rider_locations FOR SELECT
  USING (
    rider_id = auth.uid()
    OR is_admin()
    OR EXISTS (
      SELECT 1 FROM orders o
      WHERE o.rider_id = rider_locations.rider_id
        AND o.status IN ('ready', 'picked_up')
        AND (
          o.customer_id = auth.uid()
          OR EXISTS (SELECT 1 FROM restaurants r WHERE r.id = o.restaurant_id AND r.owner_id = auth.uid())
        )
    )
  );

-- ─────────────────────────────────────────────────────────
-- 8. Reviews: a review belongs to the restaurant of its order
--
-- Closed: restaurant_id came from the client, so one delivered order
-- let a customer rate any restaurant; and the update policy allowed
-- moving a review or editing is_verified / helpful_count.
-- Fixed: update_restaurant_rating ran with the customer's rights, and
-- customers cannot update restaurants, so ratings never changed.
-- ─────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.guard_reviews()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT restaurant_id INTO NEW.restaurant_id FROM orders WHERE id = NEW.order_id;
    NEW.is_verified := TRUE;
    NEW.helpful_count := 0;
    RETURN NEW;
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.order_id IS DISTINCT FROM OLD.order_id
     OR NEW.customer_id IS DISTINCT FROM OLD.customer_id
     OR NEW.restaurant_id IS DISTINCT FROM OLD.restaurant_id
     OR NEW.is_verified IS DISTINCT FROM OLD.is_verified
     OR NEW.helpful_count IS DISTINCT FROM OLD.helpful_count THEN
    RAISE EXCEPTION 'Only the ratings and the comment of a review can be edited.'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_reviews ON reviews;
CREATE TRIGGER trg_guard_reviews
  BEFORE INSERT OR UPDATE ON reviews
  FOR EACH ROW EXECUTE FUNCTION public.guard_reviews();

DROP POLICY IF EXISTS "Customers can update their own reviews" ON reviews;
CREATE POLICY "Customers can update their own reviews" ON reviews FOR UPDATE
  USING (customer_id = auth.uid() OR is_admin())
  WITH CHECK (customer_id = auth.uid() OR is_admin());

ALTER TABLE reviews DROP CONSTRAINT IF EXISTS reviews_comment_len;
ALTER TABLE reviews ADD CONSTRAINT reviews_comment_len
  CHECK (comment IS NULL OR char_length(comment) <= 2000) NOT VALID;

CREATE OR REPLACE FUNCTION public.update_restaurant_rating()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  UPDATE restaurants SET
    avg_rating = COALESCE((SELECT AVG(overall_rating) FROM reviews WHERE restaurant_id = NEW.restaurant_id), 0),
    total_reviews = (SELECT COUNT(*) FROM reviews WHERE restaurant_id = NEW.restaurant_id),
    updated_at = NOW()
  WHERE id = NEW.restaurant_id;
  RETURN NEW;
END;
$$;

-- ─────────────────────────────────────────────────────────
-- 9. Chat: size limit, and a way to report a conversation
-- ─────────────────────────────────────────────────────────
ALTER TABLE order_messages DROP CONSTRAINT IF EXISTS order_messages_len;
ALTER TABLE order_messages ADD CONSTRAINT order_messages_len
  CHECK (char_length(message) BETWEEN 1 AND 2000) NOT VALID;

CREATE TABLE IF NOT EXISTS reports (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  reporter_id      UUID NOT NULL DEFAULT auth.uid() REFERENCES users(id) ON DELETE CASCADE,
  order_id         UUID NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  reported_user_id UUID REFERENCES users(id) ON DELETE SET NULL,
  reason           TEXT NOT NULL CHECK (char_length(reason) BETWEEN 3 AND 1000),
  status           TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'reviewed', 'dismissed')),
  created_at       TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_reports_status ON reports(status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_reports_order ON reports(order_id);

ALTER TABLE reports ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE ON reports TO authenticated;

-- A report can be filed only by someone who is part of that order.
DROP POLICY IF EXISTS "Order parties can file reports" ON reports;
CREATE POLICY "Order parties can file reports" ON reports FOR INSERT
  WITH CHECK (
    reporter_id = auth.uid()
    AND status = 'open'
    AND EXISTS (
      SELECT 1 FROM orders o WHERE o.id = order_id AND (
        o.customer_id = auth.uid()
        OR o.rider_id = auth.uid()
        OR EXISTS (SELECT 1 FROM restaurants r WHERE r.id = o.restaurant_id AND r.owner_id = auth.uid())
      )
    )
  );

DROP POLICY IF EXISTS "Reporters and admins can read reports" ON reports;
CREATE POLICY "Reporters and admins can read reports" ON reports FOR SELECT
  USING (reporter_id = auth.uid() OR is_admin());

DROP POLICY IF EXISTS "Admins can resolve reports" ON reports;
CREATE POLICY "Admins can resolve reports" ON reports FOR UPDATE
  USING (is_admin()) WITH CHECK (is_admin());

-- ─────────────────────────────────────────────────────────
-- 10. Platform settings: signed-in users only, sane values
-- ─────────────────────────────────────────────────────────
DROP POLICY IF EXISTS "Anyone can read settings" ON platform_settings;
CREATE POLICY "Anyone can read settings" ON platform_settings FOR SELECT
  USING (auth.uid() IS NOT NULL);

DROP POLICY IF EXISTS "Admin can update settings" ON platform_settings;
CREATE POLICY "Admin can update settings" ON platform_settings FOR UPDATE
  USING (is_admin()) WITH CHECK (is_admin());

ALTER TABLE platform_settings DROP CONSTRAINT IF EXISTS platform_settings_ranges;
ALTER TABLE platform_settings ADD CONSTRAINT platform_settings_ranges
  CHECK (rider_base_pay >= 0 AND rider_per_km >= 0 AND min_payout >= 0
         AND platform_commission BETWEEN 0 AND 100) NOT VALID;

-- ─────────────────────────────────────────────────────────
-- 11. Account deletion (required by the app stores)
--
-- A user with no order history is removed completely. A user who took
-- part in orders cannot be removed without breaking other people's
-- records (orders reference them with ON DELETE RESTRICT), so their
-- personal data is erased and the login is disabled instead.
-- Returns 'deleted' or 'anonymized'.
-- ─────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.delete_my_account()
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_role user_role;
  v_has_history BOOLEAN;
  v_dead_email TEXT;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501';
  END IF;

  SELECT role INTO v_role FROM users WHERE id = v_uid;
  IF v_role = 'admin' THEN
    RAISE EXCEPTION 'Admin accounts are removed from the Supabase dashboard.' USING ERRCODE = '42501';
  END IF;

  IF EXISTS (
    SELECT 1 FROM orders o
    WHERE o.status IN ('pending', 'accepted', 'preparing', 'ready', 'picked_up')
      AND (
        o.customer_id = v_uid
        OR o.rider_id = v_uid
        OR EXISTS (SELECT 1 FROM restaurants r WHERE r.id = o.restaurant_id AND r.owner_id = v_uid)
      )
  ) THEN
    RAISE EXCEPTION 'You have orders in progress. Finish or cancel them first.' USING ERRCODE = 'P0001';
  END IF;

  v_has_history := EXISTS (
    SELECT 1 FROM orders o
    WHERE o.customer_id = v_uid
       OR o.rider_id = v_uid
       OR EXISTS (SELECT 1 FROM restaurants r WHERE r.id = o.restaurant_id AND r.owner_id = v_uid)
  ) OR EXISTS (SELECT 1 FROM payments WHERE user_id = v_uid);

  IF NOT v_has_history THEN
    -- public.users and everything under it goes with ON DELETE CASCADE.
    DELETE FROM auth.users WHERE id = v_uid;
    RETURN 'deleted';
  END IF;

  DELETE FROM favorites          WHERE user_id = v_uid;
  DELETE FROM notifications      WHERE user_id = v_uid;
  DELETE FROM carts              WHERE user_id = v_uid;
  DELETE FROM rider_locations    WHERE rider_id = v_uid;
  DELETE FROM order_messages     WHERE sender_id = v_uid;
  DELETE FROM delivery_addresses WHERE user_id = v_uid;
  UPDATE reviews SET comment = NULL, images = NULL WHERE customer_id = v_uid;

  UPDATE riders SET status = 'offline', vehicle_number = NULL, license_number = NULL, is_verified = FALSE
  WHERE id = v_uid;

  UPDATE restaurants SET is_open = FALSE, is_verified = FALSE, is_featured = FALSE, phone = NULL, email = NULL
  WHERE owner_id = v_uid;

  v_dead_email := 'deleted-' || v_uid || '@deleted.invalid';

  UPDATE users SET
    full_name = 'Deleted user', phone = NULL, avatar_url = NULL, push_token = NULL,
    is_active = FALSE, email = v_dead_email
  WHERE id = v_uid;

  -- Disable the login: no password, no identities, no sessions.
  UPDATE auth.users SET
    email = v_dead_email,
    encrypted_password = '',
    raw_user_meta_data = '{}'::jsonb,
    phone = NULL,
    banned_until = 'infinity'
  WHERE id = v_uid;

  IF to_regclass('auth.identities') IS NOT NULL THEN
    EXECUTE 'DELETE FROM auth.identities WHERE user_id = $1' USING v_uid;
  END IF;
  IF to_regclass('auth.sessions') IS NOT NULL THEN
    EXECUTE 'DELETE FROM auth.sessions WHERE user_id = $1' USING v_uid;
  END IF;

  RETURN 'anonymized';
END;
$$;

-- ─────────────────────────────────────────────────────────
-- 12. Who may call the new functions
-- Functions are executable by everyone by default; limit them.
-- ─────────────────────────────────────────────────────────
REVOKE ALL ON FUNCTION public.promo_discount(TEXT, NUMERIC, BOOLEAN) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.validate_promo(TEXT, NUMERIC) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.place_order(UUID, UUID, JSONB, payment_method_type, TEXT, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.delete_my_account() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.notify_order_events() FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.validate_promo(TEXT, NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION public.place_order(UUID, UUID, JSONB, payment_method_type, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.delete_my_account() TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_privileged() TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.is_verified_rider() TO anon, authenticated;

COMMIT;
