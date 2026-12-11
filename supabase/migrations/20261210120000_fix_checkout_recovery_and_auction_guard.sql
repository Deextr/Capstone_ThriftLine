-- Fix abandoned regular checkout recovery, backend auction obligation guard,
-- safe reservation expiration, and PayMongo checkout preparation/attachment diagnostics.

CREATE OR REPLACE FUNCTION public.fixed_price_checkout_has_live_session(
  p_order_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.orders target
    JOIN public.orders o
      ON o.order_id = target.order_id
      OR (
        target.checkout_group_id IS NOT NULL
        AND o.checkout_group_id = target.checkout_group_id
      )
    JOIN public.payments p ON p.order_id = o.order_id
    WHERE target.order_id = p_order_id
      AND o.auction_id IS NULL
      AND o.order_type IS DISTINCT FROM 'auction'::public.order_type_enum
      AND (
        o.order_status = 'paid'::public.order_status_enum
        OR p.payment_status = 'paid'::public.payment_status_enum
        OR (
          o.order_status = 'pending'::public.order_status_enum
          AND p.payment_status = 'pending'::public.payment_status_enum
          AND (
            (
              p.checkout_session_id IS NOT NULL
              AND btrim(p.checkout_session_id) LIKE 'cs_%'
              AND p.updated_at > now() - interval '90 minutes'
            )
            OR (
              p.checkout_session_init_locked_until IS NOT NULL
              AND p.checkout_session_init_locked_until > now()
            )
          )
        )
      )
  );
$$;

COMMENT ON FUNCTION public.fixed_price_checkout_has_live_session(uuid) IS
  'True while a fixed-price order/group is paid, has a live PayMongo checkout session within 90 minutes, or is actively initializing one.';

REVOKE ALL ON FUNCTION public.fixed_price_checkout_has_live_session(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fixed_price_checkout_has_live_session(uuid)
  TO postgres, service_role;

CREATE OR REPLACE FUNCTION public.buyer_unpaid_auction_obligation_error(
  p_buyer uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_order record;
BEGIN
  IF p_buyer IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT o.order_id, o.order_number, o.payment_due_at
  INTO v_order
  FROM public.orders o
  LEFT JOIN public.auctions a ON a.auction_id = o.auction_id
  WHERE o.buyer_id = p_buyer
    AND o.order_status = 'pending'::public.order_status_enum
    AND (
      o.auction_id IS NOT NULL
      OR o.order_type = 'auction'::public.order_type_enum
    )
    AND (o.payment_due_at IS NULL OR o.payment_due_at > now())
    AND (
      o.auction_id IS NULL
      OR (
        a.auction_id IS NOT NULL
        AND a.status = 'ended'::public.auction_status_enum
        AND a.winner_id = p_buyer
      )
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.payments p
      WHERE p.order_id = o.order_id
        AND p.payment_status IN (
          'paid'::public.payment_status_enum,
          'refunded'::public.payment_status_enum
        )
    )
  ORDER BY o.payment_due_at ASC NULLS LAST, o.created_at ASC
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  RETURN jsonb_build_object(
    'success', false,
    'code', 'auction_payment_due',
    'error', 'You have an auction payment due. Pay your auction win before starting a new checkout.',
    'order_id', v_order.order_id,
    'order_number', v_order.order_number
  );
END;
$$;

COMMENT ON FUNCTION public.buyer_unpaid_auction_obligation_error(uuid) IS
  'Authoritative backend check for a genuine active unpaid winning-auction obligation. Never matches regular fixed-price orders.';

REVOKE ALL ON FUNCTION public.buyer_unpaid_auction_obligation_error(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.buyer_unpaid_auction_obligation_error(uuid)
  TO postgres, service_role;

CREATE OR REPLACE FUNCTION public.void_unpaid_checkout(
  p_order_id uuid,
  p_restore_cart boolean,
  p_treat_as_payment_failure boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
  v_item record;
  v_released boolean := false;
  v_restored_cart boolean := false;
  v_restore_cart boolean := COALESCE(p_restore_cart, true);
BEGIN
  IF p_order_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Order not found.');
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE order_id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'Order not found.');
  END IF;

  IF v_order.checkout_source = 'buy_now' THEN
    v_restore_cart := false;
  END IF;

  IF v_order.order_status = 'paid'::public.order_status_enum
     OR EXISTS (
       SELECT 1 FROM public.payments p
       WHERE p.order_id = v_order.order_id
         AND p.payment_status = 'paid'::public.payment_status_enum
     ) THEN
    RETURN jsonb_build_object(
      'success', true,
      'already_paid', true,
      'released', false,
      'order_id', v_order.order_id
    );
  END IF;

  IF v_order.auction_id IS NOT NULL
     OR v_order.order_type = 'auction'::public.order_type_enum THEN
    UPDATE public.payments
    SET payment_status = 'failed'::public.payment_status_enum
    WHERE order_id = v_order.order_id
      AND payment_status = 'pending'::public.payment_status_enum;
    RETURN jsonb_build_object(
      'success', true,
      'already_paid', false,
      'released', false,
      'auction', true,
      'order_id', v_order.order_id
    );
  END IF;

  IF v_order.order_status = 'pending'::public.order_status_enum
     AND v_order.checkout_inventory_released THEN
    UPDATE public.orders
    SET checkout_inventory_released = false
    WHERE order_id = p_order_id;
    v_order.checkout_inventory_released := false;
  END IF;

  IF v_order.order_status = 'cancelled'::public.order_status_enum
     AND v_order.checkout_inventory_released THEN
    IF v_restore_cart THEN
      v_restored_cart := public.restore_unpaid_checkout_cart_lines(v_order.order_id);
    END IF;
    RETURN jsonb_build_object(
      'success', true,
      'already_paid', false,
      'released', false,
      'duplicate', true,
      'cart_restored', v_restored_cart,
      'order_id', v_order.order_id
    );
  END IF;

  IF v_order.order_status = 'pending'::public.order_status_enum THEN
    UPDATE public.orders
    SET order_status = 'cancelled'::public.order_status_enum
    WHERE order_id = v_order.order_id
      AND order_status = 'pending'::public.order_status_enum;

    SELECT * INTO v_order
    FROM public.orders
    WHERE order_id = p_order_id
    FOR UPDATE;
  ELSIF v_order.order_status = 'cancelled'::public.order_status_enum THEN
    IF v_order.checkout_inventory_released THEN
      IF v_restore_cart THEN
        v_restored_cart := public.restore_unpaid_checkout_cart_lines(v_order.order_id);
      END IF;
      UPDATE public.payments
      SET payment_status = 'failed'::public.payment_status_enum
      WHERE order_id = v_order.order_id
        AND payment_status = 'pending'::public.payment_status_enum;
      RETURN jsonb_build_object(
        'success', true,
        'already_paid', false,
        'released', false,
        'duplicate', true,
        'cart_restored', v_restored_cart,
        'order_id', v_order.order_id
      );
    END IF;

    SELECT * INTO v_order
    FROM public.orders
    WHERE order_id = p_order_id
    FOR UPDATE;
  ELSE
    RETURN jsonb_build_object(
      'success', false,
      'error', 'This checkout can no longer be cancelled.',
      'order_id', v_order.order_id,
      'order_status', v_order.order_status::text
    );
  END IF;

  v_released := true;

  IF COALESCE(p_treat_as_payment_failure, false) THEN
    UPDATE public.payments
    SET payment_status = 'failed'::public.payment_status_enum
    WHERE order_id = v_order.order_id
      AND payment_status = 'pending'::public.payment_status_enum;
  ELSE
    UPDATE public.payments
    SET payment_status = 'failed'::public.payment_status_enum
    WHERE order_id = v_order.order_id
      AND payment_status = 'pending'::public.payment_status_enum
      AND checkout_session_id IS NOT NULL;
  END IF;

  FOR v_item IN
    SELECT product_id, quantity
    FROM public.order_items
    WHERE order_id = v_order.order_id
      AND product_id IS NOT NULL
      AND quantity > 0
  LOOP
    PERFORM public.restore_product_stock(v_item.product_id, v_item.quantity);

    IF v_restore_cart THEN
      INSERT INTO public.cart_items (user_id, product_id, quantity)
      VALUES (v_order.buyer_id, v_item.product_id, v_item.quantity)
      ON CONFLICT (user_id, product_id)
      DO UPDATE SET
        quantity = GREATEST(public.cart_items.quantity, EXCLUDED.quantity),
        updated_at = now();
      v_restored_cart := true;
    END IF;
  END LOOP;

  UPDATE public.orders
  SET checkout_inventory_released = true
  WHERE order_id = v_order.order_id
    AND checkout_inventory_released IS DISTINCT FROM true;

  BEGIN
    IF COALESCE(p_treat_as_payment_failure, false) THEN
      PERFORM public.notify_user(
        v_order.buyer_id,
        'system',
        'Payment failed',
        CASE
          WHEN v_restore_cart
            THEN 'Your purchase was not completed. The item remains in your cart.'
          ELSE 'Your purchase was not completed. The listing is still available if stock remains.'
        END,
        jsonb_build_object('order_id', v_order.order_id)
      );
    ELSIF v_restore_cart THEN
      PERFORM public.notify_user(
        v_order.buyer_id,
        'system',
        'Checkout cancelled',
        'Your checkout was cancelled. The item remains in your cart.',
        jsonb_build_object('order_id', v_order.order_id)
      );
    ELSE
      PERFORM public.notify_user(
        v_order.buyer_id,
        'system',
        'Checkout cancelled',
        'Your checkout was cancelled. The listing is still available.',
        jsonb_build_object('order_id', v_order.order_id)
      );
    END IF;
  EXCEPTION
    WHEN OTHERS THEN
      NULL;
  END;

  RETURN jsonb_build_object(
    'success', true,
    'already_paid', false,
    'released', v_released,
    'cancelled', true,
    'abandoned', NOT COALESCE(p_treat_as_payment_failure, false),
    'cart_restored', v_restored_cart,
    'order_id', v_order.order_id
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.expire_unpaid_checkouts()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_count integer := 0;
  r record;
BEGIN
  FOR r IN
    SELECT o.order_id
    FROM public.orders o
    WHERE o.order_status = 'pending'::public.order_status_enum
      AND o.auction_id IS NULL
      AND o.order_type IS DISTINCT FROM 'auction'::public.order_type_enum
      AND o.created_at < now() - interval '90 minutes'
      AND NOT EXISTS (
        SELECT 1
        FROM public.payments p
        WHERE p.order_id = o.order_id
          AND p.payment_status = 'paid'::public.payment_status_enum
      )
    ORDER BY o.created_at ASC, o.order_id ASC
    FOR UPDATE OF o SKIP LOCKED
  LOOP
    IF public.fixed_price_checkout_has_live_session(r.order_id) THEN
      CONTINUE;
    END IF;
    PERFORM public.void_unpaid_checkout(r.order_id, true, false);
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END;
$$;

CREATE OR REPLACE FUNCTION public.restore_my_unpaid_fixed_price_checkouts()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_buyer uuid;
  v_count integer := 0;
  r record;
BEGIN
  v_buyer := auth.uid();
  IF v_buyer IS NULL THEN
    RETURN 0;
  END IF;

  FOR r IN
    SELECT o.order_id
    FROM public.orders o
    WHERE o.buyer_id = v_buyer
      AND o.order_status = 'pending'::public.order_status_enum
      AND o.auction_id IS NULL
      AND o.order_type IS DISTINCT FROM 'auction'::public.order_type_enum
      AND NOT EXISTS (
        SELECT 1
        FROM public.payments p
        WHERE p.order_id = o.order_id
          AND p.payment_status = 'paid'::public.payment_status_enum
      )
    ORDER BY o.created_at ASC, o.order_id ASC
    FOR UPDATE OF o SKIP LOCKED
  LOOP
    IF public.fixed_price_checkout_has_live_session(r.order_id) THEN
      CONTINUE;
    END IF;
    PERFORM public.void_unpaid_checkout(r.order_id, true, false);
    v_count := v_count + 1;
  END LOOP;

  RETURN v_count;
END;
$$;

COMMENT ON FUNCTION public.restore_my_unpaid_fixed_price_checkouts() IS
  'Safely releases abandoned fixed-price checkouts with no live PayMongo session (or past the 90-minute window). Preserves live PayMongo sessions, paid orders, and auction obligations.';

CREATE OR REPLACE FUNCTION public.buyer_duplicate_pending_checkout_error(
  p_buyer uuid,
  p_product_id uuid,
  p_title text
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_order_id uuid;
BEGIN
  IF p_buyer IS NULL OR p_product_id IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT o.order_id INTO v_order_id
  FROM public.orders o
  JOIN public.order_items oi ON oi.order_id = o.order_id
  WHERE o.buyer_id = p_buyer
    AND o.order_status = 'pending'::public.order_status_enum
    AND o.auction_id IS NULL
    AND COALESCE(o.order_type, 'fixed_price'::public.order_type_enum)
      = 'fixed_price'::public.order_type_enum
    AND oi.product_id = p_product_id
    AND public.fixed_price_checkout_has_live_session(o.order_id)
  ORDER BY o.created_at DESC
  LIMIT 1;

  IF v_order_id IS NULL THEN
    RETURN NULL;
  END IF;

  RETURN jsonb_build_object(
    'success', false,
    'code', 'existing_unpaid_checkout',
    'error',
      'You already have an active payment for '
      || COALESCE(NULLIF(btrim(p_title), ''), 'this item')
      || '. Finish payment or cancel it first.',
    'order_id', v_order_id
  );
END;
$$;

REVOKE ALL ON FUNCTION public.buyer_duplicate_pending_checkout_error(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.buyer_duplicate_pending_checkout_error(uuid, uuid, text)
  TO postgres, service_role;

CREATE OR REPLACE FUNCTION public.checkout_selected_cart(
  p_address_id uuid,
  p_product_ids uuid[]
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_buyer uuid;
  v_address public.addresses%ROWTYPE;
  v_snapshot jsonb := '{}'::jsonb;
  v_seller uuid;
  v_order_id uuid;
  v_subtotal numeric(12, 2);
  v_shipping numeric(12, 2);
  v_platform numeric(12, 2);
  v_total numeric(12, 2);
  v_order_ids uuid[] := ARRAY[]::uuid[];
  v_created integer := 0;
  r record;
  v_avail integer;
  v_status product_status_enum;
  v_type listing_type_enum;
  v_price numeric(12, 2);
  v_lines jsonb;
  v_dup jsonb;
  v_auction_err jsonb;
BEGIN
  v_buyer := auth.uid();
  IF v_buyer IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Please sign in to check out.');
  END IF;

  IF p_product_ids IS NULL OR cardinality(p_product_ids) = 0 THEN
    RETURN jsonb_build_object('success', false, 'error', 'Select at least one item to check out.');
  END IF;

  IF p_address_id IS NOT NULL THEN
    SELECT * INTO v_address
    FROM public.addresses
    WHERE address_id = p_address_id
      AND user_id = v_buyer;

    IF NOT FOUND THEN
      RETURN jsonb_build_object('success', false, 'error', 'Choose one of your saved delivery addresses.');
    END IF;

    v_snapshot := public.order_address_snapshot(p_address_id);
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext(v_buyer::text));

  PERFORM public.expire_unpaid_checkouts();
  PERFORM public.expire_auction_payment_offers();

  v_auction_err := public.buyer_unpaid_auction_obligation_error(v_buyer);
  IF v_auction_err IS NOT NULL THEN
    RETURN v_auction_err;
  END IF;

  -- Release buyer's own abandoned session-less fixed-price checkouts (and group siblings)
  -- touching these items before checking stock so retries do not deadlock on stale holds.
  FOR r IN
    WITH matching_orders AS (
      SELECT DISTINCT o.order_id, o.checkout_group_id
      FROM public.orders o
      JOIN public.order_items oi ON oi.order_id = o.order_id
      WHERE o.buyer_id = v_buyer
        AND o.order_status = 'pending'::public.order_status_enum
        AND o.auction_id IS NULL
        AND o.order_type IS DISTINCT FROM 'auction'::public.order_type_enum
        AND oi.product_id = ANY (p_product_ids)
        AND NOT public.fixed_price_checkout_has_live_session(o.order_id)
    )
    SELECT DISTINCT o.order_id
    FROM public.orders o
    JOIN matching_orders m
      ON o.order_id = m.order_id
      OR (
        m.checkout_group_id IS NOT NULL
        AND o.checkout_group_id = m.checkout_group_id
      )
    WHERE o.buyer_id = v_buyer
      AND o.order_status = 'pending'::public.order_status_enum
      AND o.auction_id IS NULL
      AND o.order_type IS DISTINCT FROM 'auction'::public.order_type_enum
      AND NOT public.fixed_price_checkout_has_live_session(o.order_id)
  LOOP
    PERFORM public.void_unpaid_checkout(r.order_id, true, false);
  END LOOP;

  CREATE TEMP TABLE IF NOT EXISTS tmp_checkout_lines (
    product_id uuid PRIMARY KEY,
    seller_id uuid NOT NULL,
    quantity integer NOT NULL,
    unit_price numeric(12, 2) NOT NULL,
    title text NOT NULL,
    image_url text,
    size text
  ) ON COMMIT DROP;

  DELETE FROM tmp_checkout_lines WHERE TRUE;

  INSERT INTO tmp_checkout_lines (
    product_id, seller_id, quantity, unit_price, title, image_url, size
  )
  SELECT
    p.product_id,
    p.seller_id,
    c.quantity,
    p.price,
    COALESCE(NULLIF(btrim(p.name), ''), 'Listing'),
    (
      SELECT pi.image_url
      FROM public.product_images pi
      WHERE pi.product_id = p.product_id
      ORDER BY pi.is_primary DESC NULLS LAST, pi.display_order ASC
      LIMIT 1
    ),
    p.size
  FROM public.cart_items c
  JOIN public.products p ON p.product_id = c.product_id
  WHERE c.user_id = v_buyer
    AND p.product_id = ANY (p_product_ids)
    AND p.listing_type = 'fixed_price'::listing_type_enum
    AND p.status = 'active'::product_status_enum
    AND p.seller_id IS DISTINCT FROM v_buyer;

  IF NOT EXISTS (SELECT 1 FROM tmp_checkout_lines) THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'Selected items are no longer available in your cart.'
    );
  END IF;

  v_dup := public.validate_tmp_checkout_no_duplicate_pending(v_buyer);
  IF v_dup IS NULL OR v_dup->>'success' IS DISTINCT FROM 'true' THEN
    RETURN COALESCE(v_dup, jsonb_build_object('success', false, 'error', 'Checkout validation failed.'));
  END IF;

  PERFORM 1
  FROM public.products p
  JOIN tmp_checkout_lines t ON t.product_id = p.product_id
  FOR UPDATE OF p;

  FOR r IN SELECT * FROM tmp_checkout_lines
  LOOP
    IF r.seller_id IS NULL THEN
      RETURN jsonb_build_object('success', false, 'error', 'A listing is missing its seller.');
    END IF;
    IF r.seller_id = v_buyer THEN
      RETURN jsonb_build_object('success', false, 'error', 'You cannot purchase your own listing.');
    END IF;

    SELECT p.quantity_available, p.status, p.listing_type, p.price
    INTO v_avail, v_status, v_type, v_price
    FROM public.products p
    WHERE p.product_id = r.product_id;

    IF v_status IS DISTINCT FROM 'active'::product_status_enum
       OR v_type IS DISTINCT FROM 'fixed_price'::listing_type_enum THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', COALESCE(r.title, 'This item') || ' is no longer available.'
      );
    END IF;

    IF v_price IS DISTINCT FROM r.unit_price THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'The price of ' || COALESCE(r.title, 'this item') ||
          ' has changed. Refresh your cart.'
      );
    END IF;

    IF COALESCE(v_avail, 0) < r.quantity THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'Available stock has changed. Only ' ||
          COALESCE(v_avail, 0)::text || ' left of ' ||
          COALESCE(r.title, 'this item') ||
          '. Update the quantity and try again.'
      );
    END IF;
  END LOOP;

  FOR v_seller IN
    SELECT DISTINCT seller_id FROM tmp_checkout_lines ORDER BY seller_id
  LOOP
    SELECT COALESCE(sum(quantity * unit_price), 0)
    INTO v_subtotal
    FROM tmp_checkout_lines
    WHERE seller_id = v_seller;

    SELECT COALESCE(
      jsonb_agg(
        jsonb_build_object('product_id', t.product_id, 'quantity', t.quantity)
        ORDER BY t.product_id
      ),
      '[]'::jsonb
    )
    INTO v_lines
    FROM tmp_checkout_lines t
    WHERE t.seller_id = v_seller;

    v_shipping := public.calculate_shop_fixed_shipping(v_seller, v_lines);
    v_platform := round(v_subtotal * 0.02, 2);
    v_total := v_subtotal + v_shipping + v_platform;

    INSERT INTO public.orders (
      order_number, buyer_id, seller_id, order_type, order_status,
      subtotal, shipping_fee, platform_fee, total_amount, shipping_address
    )
    VALUES (
      public.next_order_number(),
      v_buyer,
      v_seller,
      'fixed_price'::order_type_enum,
      'pending'::order_status_enum,
      v_subtotal,
      v_shipping,
      v_platform,
      v_total,
      v_snapshot
    )
    RETURNING order_id INTO v_order_id;

    INSERT INTO public.order_items (
      order_id, product_id, title, image_url, size, unit_price, quantity, line_total
    )
    SELECT
      v_order_id, t.product_id, t.title, t.image_url, t.size,
      t.unit_price, t.quantity, round(t.unit_price * t.quantity, 2)
    FROM tmp_checkout_lines t
    WHERE t.seller_id = v_seller;

    FOR r IN
      SELECT product_id, quantity FROM tmp_checkout_lines WHERE seller_id = v_seller
    LOOP
      PERFORM public.consume_product_stock(r.product_id, r.quantity);
    END LOOP;

    v_order_ids := array_append(v_order_ids, v_order_id);
    v_created := v_created + 1;
  END LOOP;

  DELETE FROM public.cart_items c
  USING tmp_checkout_lines t
  WHERE c.user_id = v_buyer
    AND c.product_id = t.product_id;

  RETURN jsonb_build_object(
    'success', true,
    'order_ids', to_jsonb(v_order_ids),
    'order_id', v_order_ids[1],
    'count', v_created
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.checkout_cart(
  p_address_id uuid,
  p_product_id uuid DEFAULT NULL,
  p_quantity integer DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_buyer uuid;
  v_address public.addresses%ROWTYPE;
  v_snapshot jsonb := '{}'::jsonb;
  v_seller uuid;
  v_order_id uuid;
  v_subtotal numeric(12, 2);
  v_shipping numeric(12, 2);
  v_platform numeric(12, 2);
  v_total numeric(12, 2);
  v_order_ids uuid[] := ARRAY[]::uuid[];
  v_created integer := 0;
  r record;
  v_avail integer;
  v_status product_status_enum;
  v_type listing_type_enum;
  v_price numeric(12, 2);
  v_lines jsonb;
  v_dup jsonb;
  v_auction_err jsonb;
BEGIN
  v_buyer := auth.uid();
  IF v_buyer IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Please sign in to check out.');
  END IF;

  IF p_address_id IS NOT NULL THEN
    SELECT * INTO v_address
    FROM public.addresses
    WHERE address_id = p_address_id
      AND user_id = v_buyer;

    IF NOT FOUND THEN
      RETURN jsonb_build_object('success', false, 'error', 'Choose one of your saved delivery addresses.');
    END IF;

    v_snapshot := public.order_address_snapshot(p_address_id);
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext(v_buyer::text));

  PERFORM public.expire_unpaid_checkouts();
  PERFORM public.expire_auction_payment_offers();

  v_auction_err := public.buyer_unpaid_auction_obligation_error(v_buyer);
  IF v_auction_err IS NOT NULL THEN
    RETURN v_auction_err;
  END IF;

  -- Release buyer's own abandoned session-less fixed-price checkouts (and group siblings)
  -- touching targeted items before checking stock so retrying the same item works cleanly.
  FOR r IN
    WITH matching_orders AS (
      SELECT DISTINCT o.order_id, o.checkout_group_id
      FROM public.orders o
      JOIN public.order_items oi ON oi.order_id = o.order_id
      WHERE o.buyer_id = v_buyer
        AND o.order_status = 'pending'::public.order_status_enum
        AND o.auction_id IS NULL
        AND o.order_type IS DISTINCT FROM 'auction'::public.order_type_enum
        AND (
          p_product_id IS NULL
          OR oi.product_id = p_product_id
        )
        AND NOT public.fixed_price_checkout_has_live_session(o.order_id)
    )
    SELECT DISTINCT o.order_id
    FROM public.orders o
    JOIN matching_orders m
      ON o.order_id = m.order_id
      OR (
        m.checkout_group_id IS NOT NULL
        AND o.checkout_group_id = m.checkout_group_id
      )
    WHERE o.buyer_id = v_buyer
      AND o.order_status = 'pending'::public.order_status_enum
      AND o.auction_id IS NULL
      AND o.order_type IS DISTINCT FROM 'auction'::public.order_type_enum
      AND NOT public.fixed_price_checkout_has_live_session(o.order_id)
  LOOP
    PERFORM public.void_unpaid_checkout(r.order_id, true, false);
  END LOOP;

  CREATE TEMP TABLE IF NOT EXISTS tmp_checkout_lines (
    product_id uuid PRIMARY KEY,
    seller_id uuid NOT NULL,
    quantity integer NOT NULL,
    unit_price numeric(12, 2) NOT NULL,
    title text NOT NULL,
    image_url text,
    size text
  ) ON COMMIT DROP;

  DELETE FROM tmp_checkout_lines WHERE TRUE;

  IF p_product_id IS NOT NULL THEN
    INSERT INTO tmp_checkout_lines (
      product_id, seller_id, quantity, unit_price, title, image_url, size
    )
    SELECT
      p.product_id,
      p.seller_id,
      c.quantity,
      p.price,
      COALESCE(NULLIF(btrim(p.name), ''), 'Listing'),
      (
        SELECT pi.image_url
        FROM public.product_images pi
        WHERE pi.product_id = p.product_id
        ORDER BY pi.is_primary DESC NULLS LAST, pi.display_order ASC
        LIMIT 1
      ),
      p.size
    FROM public.products p
    JOIN public.cart_items c
      ON c.product_id = p.product_id AND c.user_id = v_buyer
    WHERE p.product_id = p_product_id
      AND p.listing_type = 'fixed_price'::listing_type_enum
      AND p.status = 'active'::product_status_enum;

    IF NOT EXISTS (SELECT 1 FROM tmp_checkout_lines) THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'Add this item to your cart before checkout.'
      );
    END IF;
  ELSE
    INSERT INTO tmp_checkout_lines (
      product_id, seller_id, quantity, unit_price, title, image_url, size
    )
    SELECT
      p.product_id,
      p.seller_id,
      c.quantity,
      p.price,
      COALESCE(NULLIF(btrim(p.name), ''), 'Listing'),
      (
        SELECT pi.image_url
        FROM public.product_images pi
        WHERE pi.product_id = p.product_id
        ORDER BY pi.is_primary DESC NULLS LAST, pi.display_order ASC
        LIMIT 1
      ),
      p.size
    FROM public.cart_items c
    JOIN public.products p ON p.product_id = c.product_id
    WHERE c.user_id = v_buyer
      AND p.listing_type = 'fixed_price'::listing_type_enum
      AND p.status = 'active'::product_status_enum
      AND p.seller_id IS DISTINCT FROM v_buyer;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM tmp_checkout_lines) THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'Your cart has no items that can be checked out.'
    );
  END IF;

  v_dup := public.validate_tmp_checkout_no_duplicate_pending(v_buyer);
  IF v_dup IS NULL OR v_dup->>'success' IS DISTINCT FROM 'true' THEN
    RETURN COALESCE(v_dup, jsonb_build_object('success', false, 'error', 'Checkout validation failed.'));
  END IF;

  PERFORM 1
  FROM public.products p
  JOIN tmp_checkout_lines t ON t.product_id = p.product_id
  FOR UPDATE OF p;

  FOR r IN SELECT * FROM tmp_checkout_lines
  LOOP
    IF r.seller_id IS NULL THEN
      RETURN jsonb_build_object('success', false, 'error', 'A listing is missing its seller.');
    END IF;
    IF r.seller_id = v_buyer THEN
      RETURN jsonb_build_object('success', false, 'error', 'You cannot purchase your own listing.');
    END IF;

    SELECT p.quantity_available, p.status, p.listing_type, p.price
    INTO v_avail, v_status, v_type, v_price
    FROM public.products p
    WHERE p.product_id = r.product_id;

    IF v_status IS DISTINCT FROM 'active'::product_status_enum
       OR v_type IS DISTINCT FROM 'fixed_price'::listing_type_enum THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', COALESCE(r.title, 'This item') || ' is no longer available.'
      );
    END IF;

    IF v_price IS DISTINCT FROM r.unit_price THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'The price of ' || COALESCE(r.title, 'this item') ||
          ' has changed. Refresh your cart.'
      );
    END IF;

    IF COALESCE(v_avail, 0) < r.quantity THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'Available stock has changed. Only ' ||
          COALESCE(v_avail, 0)::text || ' left of ' ||
          COALESCE(r.title, 'this item') ||
          '. Update the quantity and try again.'
      );
    END IF;
  END LOOP;

  FOR v_seller IN
    SELECT DISTINCT seller_id FROM tmp_checkout_lines ORDER BY seller_id
  LOOP
    SELECT COALESCE(sum(quantity * unit_price), 0)
    INTO v_subtotal
    FROM tmp_checkout_lines
    WHERE seller_id = v_seller;

    SELECT COALESCE(
      jsonb_agg(
        jsonb_build_object('product_id', t.product_id, 'quantity', t.quantity)
        ORDER BY t.product_id
      ),
      '[]'::jsonb
    )
    INTO v_lines
    FROM tmp_checkout_lines t
    WHERE t.seller_id = v_seller;

    v_shipping := public.calculate_shop_fixed_shipping(v_seller, v_lines);
    v_platform := round(v_subtotal * 0.02, 2);
    v_total := v_subtotal + v_shipping + v_platform;

    INSERT INTO public.orders (
      order_number,
      buyer_id,
      seller_id,
      order_type,
      order_status,
      subtotal,
      shipping_fee,
      platform_fee,
      total_amount,
      shipping_address
    )
    VALUES (
      public.next_order_number(),
      v_buyer,
      v_seller,
      'fixed_price'::order_type_enum,
      'pending'::order_status_enum,
      v_subtotal,
      v_shipping,
      v_platform,
      v_total,
      v_snapshot
    )
    RETURNING order_id INTO v_order_id;

    INSERT INTO public.order_items (
      order_id, product_id, title, image_url, size, unit_price, quantity, line_total
    )
    SELECT
      v_order_id,
      t.product_id,
      t.title,
      t.image_url,
      t.size,
      t.unit_price,
      t.quantity,
      round(t.unit_price * t.quantity, 2)
    FROM tmp_checkout_lines t
    WHERE t.seller_id = v_seller;

    FOR r IN SELECT product_id, quantity FROM tmp_checkout_lines WHERE seller_id = v_seller
    LOOP
      PERFORM public.consume_product_stock(r.product_id, r.quantity);
    END LOOP;

    v_order_ids := array_append(v_order_ids, v_order_id);
    v_created := v_created + 1;
  END LOOP;

  DELETE FROM public.cart_items c
  USING tmp_checkout_lines t
  WHERE c.user_id = v_buyer
    AND c.product_id = t.product_id;

  RETURN jsonb_build_object(
    'success', true,
    'order_ids', to_jsonb(v_order_ids),
    'order_id', v_order_ids[1],
    'count', v_created
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.prepare_paymongo_checkout(
  p_order_id uuid,
  p_channel text DEFAULT 'qrph',
  p_buyer_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_buyer uuid;
  v_jwt_role text := COALESCE(auth.jwt() ->> 'role', auth.role());
  v_order public.orders%ROWTYPE;
  v_sib public.orders%ROWTYPE;
  v_payment public.payments%ROWTYPE;
  v_lead public.payments%ROWTYPE;
  v_centavos integer := 0;
  v_reuse boolean := false;
  v_channel text;
  v_count integer := 0;
BEGIN
  PERFORM public.expire_unpaid_checkouts();
  PERFORM public.expire_auction_payment_offers();

  v_buyer := auth.uid();
  IF p_buyer_id IS NOT NULL THEN
    IF v_jwt_role = 'service_role' THEN
      v_buyer := p_buyer_id;
    ELSIF v_buyer IS NULL OR v_buyer IS DISTINCT FROM p_buyer_id THEN
      RETURN jsonb_build_object(
        'success', false,
        'error_code', 'invalid_checkout_info',
        'error', 'Order not found.'
      );
    END IF;
  END IF;

  IF v_buyer IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'error_code', 'unauthenticated',
      'error', 'Please sign in to pay.'
    );
  END IF;

  v_channel := lower(btrim(COALESCE(p_channel, 'qrph')));
  IF v_channel IS DISTINCT FROM 'qrph' THEN
    RETURN jsonb_build_object(
      'success', false,
      'error_code', 'invalid_checkout_info',
      'error', 'Pay with QR Ph.'
    );
  END IF;

  IF p_order_id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'error_code', 'invalid_checkout_info',
      'error', 'Order not found.'
    );
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE order_id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'success', false,
      'error_code', 'invalid_checkout_info',
      'error', 'Order not found.'
    );
  END IF;

  IF v_order.buyer_id IS DISTINCT FROM v_buyer THEN
    IF v_order.passed_bidder_id IS NOT DISTINCT FROM v_buyer
       OR v_order.auction_id IS NOT NULL THEN
      RETURN jsonb_build_object(
        'success', false,
        'error_code', 'checkout_session_expired',
        'error', 'Your payment window for this auction has ended.'
      );
    END IF;
    RETURN jsonb_build_object(
      'success', false,
      'error_code', 'invalid_checkout_info',
      'error', 'Order not found.'
    );
  END IF;

  IF v_order.auction_id IS NOT NULL
     AND v_order.payment_due_at IS NOT NULL
     AND v_order.payment_due_at <= now() THEN
    RETURN jsonb_build_object(
      'success', false,
      'error_code', 'checkout_session_expired',
      'error', 'Your payment window for this auction has ended.'
    );
  END IF;

  IF v_order.order_status = 'cancelled'::public.order_status_enum THEN
    RETURN jsonb_build_object(
      'success', false,
      'error_code', 'checkout_session_expired',
      'error',
      CASE
        WHEN v_order.auction_id IS NOT NULL
          THEN 'Your payment window for this auction has ended.'
        WHEN v_order.checkout_source = 'buy_now'
          THEN 'This checkout was not completed. The listing is still available if stock remains.'
        ELSE 'This checkout was not completed. The item is back in your cart.'
      END
    );
  END IF;

  IF v_order.order_status = 'disputed'::public.order_status_enum THEN
    RETURN jsonb_build_object(
      'success', false,
      'error_code', 'invalid_checkout_info',
      'error', 'This order cannot be paid.'
    );
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.orders o
    WHERE o.buyer_id = v_buyer
      AND (
        o.order_id = v_order.order_id
        OR (
          v_order.checkout_group_id IS NOT NULL
          AND v_order.auction_id IS NULL
          AND o.checkout_group_id = v_order.checkout_group_id
          AND o.auction_id IS NULL
        )
      )
      AND (
        o.order_status = 'paid'::public.order_status_enum
        OR EXISTS (
          SELECT 1 FROM public.payments p
          WHERE p.order_id = o.order_id
            AND p.payment_status = 'paid'::public.payment_status_enum
        )
      )
  ) THEN
    RETURN jsonb_build_object(
      'success', true,
      'already_paid', true,
      'order_id', v_order.order_id,
      'order_number', v_order.order_number,
      'checkout_group_id', v_order.checkout_group_id
    );
  END IF;

  IF v_order.order_status IS DISTINCT FROM 'pending'::public.order_status_enum THEN
    RETURN jsonb_build_object(
      'success', true,
      'already_paid', true,
      'order_id', v_order.order_id,
      'order_number', v_order.order_number
    );
  END IF;

  IF v_order.auction_id IS NULL
     AND COALESCE(v_order.order_type, 'fixed_price'::public.order_type_enum)
       = 'fixed_price'::public.order_type_enum THEN
    PERFORM public.heal_pending_fixed_price_order_totals(v_order.order_id);
    SELECT * INTO v_order
    FROM public.orders
    WHERE order_id = p_order_id
    FOR UPDATE;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.orders o
    WHERE o.buyer_id = v_buyer
      AND o.order_status = 'pending'::public.order_status_enum
      AND (
        o.order_id = v_order.order_id
        OR (
          v_order.checkout_group_id IS NOT NULL
          AND v_order.auction_id IS NULL
          AND o.checkout_group_id = v_order.checkout_group_id
          AND o.auction_id IS NULL
        )
      )
      AND NOT public.order_delivery_address_ready(o.shipping_address)
  ) THEN
    RETURN jsonb_build_object(
      'success', false,
      'error_code', 'invalid_checkout_info',
      'error', 'Add a delivery address before paying.'
    );
  END IF;

  FOR v_sib IN
    SELECT *
    FROM public.orders o
    WHERE o.buyer_id = v_buyer
      AND o.order_status = 'pending'::public.order_status_enum
      AND (
        o.order_id = v_order.order_id
        OR (
          v_order.checkout_group_id IS NOT NULL
          AND v_order.auction_id IS NULL
          AND o.checkout_group_id = v_order.checkout_group_id
          AND o.auction_id IS NULL
        )
      )
    ORDER BY o.created_at, o.order_id
    FOR UPDATE
  LOOP
    v_payment := public.ensure_pending_order_payment(v_sib, v_channel);
    v_centavos := v_centavos + COALESCE(v_payment.amount_centavos, 0);
    v_count := v_count + 1;
    IF v_sib.order_id = v_order.order_id THEN
      v_lead := v_payment;
    END IF;
  END LOOP;

  IF v_lead.payment_id IS NULL OR v_centavos < 1 THEN
    RETURN jsonb_build_object(
      'success', false,
      'error_code', 'invalid_checkout_info',
      'error', 'This order has no payable amount.'
    );
  END IF;

  IF v_lead.checkout_session_id IS NOT NULL
     AND v_lead.checkout_url IS NOT NULL
     AND v_lead.paymongo_channel IS NOT DISTINCT FROM v_channel
     AND v_lead.updated_at > now() - interval '15 minutes'
     AND (
       v_order.auction_offer_started_at IS NULL
       OR v_lead.created_at >= v_order.auction_offer_started_at
     ) THEN
    v_reuse := true;
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'already_paid', false,
    'reuse', v_reuse,
    'payment_id', v_lead.payment_id,
    'order_id', v_order.order_id,
    'order_ids', (
      SELECT coalesce(jsonb_agg(o.order_id ORDER BY o.created_at), '[]'::jsonb)
      FROM public.orders o
      WHERE o.buyer_id = v_buyer
        AND o.order_status = 'pending'::public.order_status_enum
        AND (
          o.order_id = v_order.order_id
          OR (
            v_order.checkout_group_id IS NOT NULL
            AND o.checkout_group_id = v_order.checkout_group_id
          )
        )
    ),
    'checkout_group_id', v_order.checkout_group_id,
    'order_count', v_count,
    'order_number', v_order.order_number,
    'total_amount', (v_centavos::numeric / 100),
    'amount_centavos', v_centavos,
    'currency', 'PHP',
    'channel', v_channel,
    'checkout_url', CASE WHEN v_reuse THEN v_lead.checkout_url ELSE NULL END,
    'session_id', CASE WHEN v_reuse THEN v_lead.checkout_session_id ELSE NULL END,
    'previous_session_id', CASE WHEN v_reuse THEN NULL ELSE v_lead.checkout_session_id END
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.attach_paymongo_checkout(
  p_payment_id uuid,
  p_session_id text,
  p_checkout_url text,
  p_buyer_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_payment public.payments%ROWTYPE;
  v_order public.orders%ROWTYPE;
BEGIN
  IF p_buyer_id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'error_code', 'unauthenticated',
      'error', 'Please sign in to pay.'
    );
  END IF;

  IF p_payment_id IS NULL
     OR p_session_id IS NULL OR btrim(p_session_id) = ''
     OR p_checkout_url IS NULL OR btrim(p_checkout_url) = '' THEN
    RETURN jsonb_build_object(
      'success', false,
      'error_code', 'payment_init_failed',
      'error', 'Could not start your payment session. Please try again.'
    );
  END IF;

  SELECT * INTO v_payment
  FROM public.payments
  WHERE payment_id = p_payment_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'success', false,
      'error_code', 'invalid_checkout_info',
      'error', 'Order not found.'
    );
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE order_id = v_payment.order_id
  FOR UPDATE;

  IF NOT FOUND OR v_order.buyer_id IS DISTINCT FROM p_buyer_id THEN
    RETURN jsonb_build_object(
      'success', false,
      'error_code', 'invalid_checkout_info',
      'error', 'Order not found.'
    );
  END IF;

  IF btrim(p_session_id) NOT LIKE 'cs_%'
     OR btrim(p_checkout_url) !~* '^https://([a-z0-9-]+\.)?paymongo\.com/'
     OR btrim(p_checkout_url) ~ '[@[:space:]]' THEN
    RETURN jsonb_build_object(
      'success', false,
      'error_code', 'payment_init_failed',
      'error', 'Could not start your payment session. Please try again.'
    );
  END IF;

  IF v_order.order_status IS DISTINCT FROM 'pending'::public.order_status_enum
     OR v_payment.payment_status = 'paid'::public.payment_status_enum THEN
    IF v_order.order_status = 'cancelled'::public.order_status_enum
       AND v_payment.payment_status IS DISTINCT FROM 'paid'::public.payment_status_enum THEN
      RETURN jsonb_build_object(
        'success', false,
        'error_code', 'checkout_session_expired',
        'error', 'This checkout expired before payment started. Please start checkout again.'
      );
    END IF;
    RETURN jsonb_build_object(
      'success', true,
      'already_paid', true,
      'order_id', v_order.order_id
    );
  END IF;

  IF v_payment.checkout_session_id IS NOT DISTINCT FROM btrim(p_session_id)
     AND v_payment.checkout_url IS NOT DISTINCT FROM btrim(p_checkout_url)
     AND v_payment.payment_status = 'pending'::public.payment_status_enum THEN
    UPDATE public.payments
    SET checkout_session_init_locked_until = NULL
    WHERE payment_id = v_payment.payment_id;
    RETURN jsonb_build_object(
      'success', true,
      'already_paid', false,
      'payment_id', v_payment.payment_id,
      'order_id', v_order.order_id,
      'session_id', btrim(p_session_id),
      'checkout_url', btrim(p_checkout_url)
    );
  END IF;

  IF v_payment.payment_status IS DISTINCT FROM 'pending'::public.payment_status_enum THEN
    IF v_order.order_status = 'pending'::public.order_status_enum
       AND v_payment.payment_status = 'failed'::public.payment_status_enum THEN
      UPDATE public.payments
      SET payment_status = 'pending'::public.payment_status_enum,
          checkout_session_id = NULL,
          checkout_url = NULL,
          transaction_reference = NULL,
          paymongo_payment_id = NULL,
          updated_at = now()
      WHERE payment_id = v_payment.payment_id
      RETURNING * INTO v_payment;
    ELSE
      RETURN jsonb_build_object(
        'success', false,
        'error_code', 'payment_init_failed',
        'error', 'Could not start your payment session. Please try again.'
      );
    END IF;
  END IF;

  UPDATE public.payments
  SET checkout_session_id = btrim(p_session_id),
      checkout_url = btrim(p_checkout_url),
      transaction_reference = btrim(p_session_id),
      payment_method = 'paymongo'::public.payment_method_enum,
      checkout_session_init_locked_until = NULL
  WHERE payment_id = v_payment.payment_id;

  RETURN jsonb_build_object(
    'success', true,
    'already_paid', false,
    'payment_id', v_payment.payment_id,
    'order_id', v_order.order_id,
    'session_id', btrim(p_session_id),
    'checkout_url', btrim(p_checkout_url)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.prepare_paymongo_checkout(uuid, text, uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.prepare_paymongo_checkout(uuid, text, uuid)
  TO authenticated, postgres, service_role;

REVOKE ALL ON FUNCTION public.attach_paymongo_checkout(uuid, text, text, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.attach_paymongo_checkout(uuid, text, text, uuid)
  TO postgres, service_role;

REVOKE ALL ON FUNCTION public.checkout_cart(uuid, uuid, integer)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.checkout_cart(uuid, uuid, integer)
  TO authenticated, postgres, service_role;

REVOKE ALL ON FUNCTION public.checkout_selected_cart(uuid, uuid[])
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.checkout_selected_cart(uuid, uuid[])
  TO authenticated, postgres, service_role;

REVOKE ALL ON FUNCTION public.void_unpaid_checkout(uuid, boolean, boolean)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.void_unpaid_checkout(uuid, boolean, boolean)
  TO postgres, service_role;

REVOKE ALL ON FUNCTION public.expire_unpaid_checkouts()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.expire_unpaid_checkouts()
  TO postgres, service_role;

REVOKE ALL ON FUNCTION public.claim_paymongo_checkout_session_init(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_paymongo_checkout_session_init(uuid, uuid)
  TO postgres, service_role;

REVOKE ALL ON FUNCTION public.release_paymongo_checkout_session_init(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.release_paymongo_checkout_session_init(uuid)
  TO postgres, service_role;

REVOKE ALL ON FUNCTION public.restore_my_unpaid_fixed_price_checkouts()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.restore_my_unpaid_fixed_price_checkouts()
  TO authenticated, postgres, service_role;
