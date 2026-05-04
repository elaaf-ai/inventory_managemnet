-- ============================================================
-- INVENTORY MANAGEMENT SYSTEM - PostgreSQL Schema
-- ============================================================
-- Compatible with: PostgreSQL 13+
-- Run this file once on a fresh database before importing workflows
-- ============================================================

-- Enable UUID generation
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- ============================================================
-- TABLE: products
-- Core product catalog with stock tracking
-- ============================================================
CREATE TABLE IF NOT EXISTS products (
  id                   UUID         PRIMARY KEY DEFAULT gen_random_uuid(),
  sku                  VARCHAR(50)  UNIQUE NOT NULL,
  name                 VARCHAR(255) NOT NULL,
  description          TEXT,
  category             VARCHAR(100) NOT NULL DEFAULT 'Uncategorized',
  price                DECIMAL(10,2) NOT NULL CHECK (price >= 0),
  quantity             INTEGER      NOT NULL DEFAULT 0 CHECK (quantity >= 0),
  low_stock_threshold  INTEGER      NOT NULL DEFAULT 10 CHECK (low_stock_threshold >= 0),
  is_active            BOOLEAN      NOT NULL DEFAULT true,
  created_at           TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
  updated_at           TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_products_sku       ON products(sku);
CREATE INDEX IF NOT EXISTS idx_products_category  ON products(category);
CREATE INDEX IF NOT EXISTS idx_products_active    ON products(is_active);
CREATE INDEX IF NOT EXISTS idx_products_low_stock ON products(quantity, low_stock_threshold)
  WHERE is_active = true;

-- ============================================================
-- TABLE: orders
-- Customer orders header record
-- ============================================================
CREATE TABLE IF NOT EXISTS orders (
  id              UUID         PRIMARY KEY DEFAULT gen_random_uuid(),
  order_number    VARCHAR(50)  UNIQUE NOT NULL,
  customer_name   VARCHAR(255) NOT NULL,
  customer_email  VARCHAR(255),
  status          VARCHAR(50)  NOT NULL DEFAULT 'pending'
                    CHECK (status IN ('pending','confirmed','shipped','delivered','cancelled')),
  total_amount    DECIMAL(10,2) NOT NULL DEFAULT 0 CHECK (total_amount >= 0),
  notes           TEXT,
  created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_orders_status        ON orders(status);
CREATE INDEX IF NOT EXISTS idx_orders_created_at    ON orders(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_orders_customer_email ON orders(customer_email);

-- ============================================================
-- TABLE: order_items
-- Line items belonging to an order
-- ============================================================
CREATE TABLE IF NOT EXISTS order_items (
  id            UUID         PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id      UUID         NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  product_id    UUID         NOT NULL REFERENCES products(id),
  sku           VARCHAR(50)  NOT NULL,
  product_name  VARCHAR(255) NOT NULL,
  quantity      INTEGER      NOT NULL CHECK (quantity > 0),
  unit_price    DECIMAL(10,2) NOT NULL CHECK (unit_price >= 0),
  subtotal      DECIMAL(10,2) GENERATED ALWAYS AS (quantity * unit_price) STORED,
  created_at    TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_order_items_order_id   ON order_items(order_id);
CREATE INDEX IF NOT EXISTS idx_order_items_product_id ON order_items(product_id);

-- ============================================================
-- TABLE: inventory_logs
-- Full audit trail of every stock movement
-- ============================================================
CREATE TABLE IF NOT EXISTS inventory_logs (
  id               UUID         PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id       UUID         NOT NULL REFERENCES products(id),
  product_sku      VARCHAR(50)  NOT NULL,
  action           VARCHAR(50)  NOT NULL
                     CHECK (action IN (
                       'created','updated','deleted',
                       'stock_added','stock_removed',
                       'order_fulfilled','order_cancelled',
                       'adjustment'
                     )),
  quantity_change  INTEGER      NOT NULL DEFAULT 0,
  quantity_before  INTEGER      NOT NULL,
  quantity_after   INTEGER      NOT NULL,
  reference_type   VARCHAR(50),   -- 'order' | 'manual' | 'return' | 'adjustment'
  reference_id     UUID,          -- links to orders.id or other sources
  performed_by     VARCHAR(255)   DEFAULT 'system',
  notes            TEXT,
  created_at       TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_inv_logs_product_id  ON inventory_logs(product_id);
CREATE INDEX IF NOT EXISTS idx_inv_logs_action      ON inventory_logs(action);
CREATE INDEX IF NOT EXISTS idx_inv_logs_created_at  ON inventory_logs(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_inv_logs_reference   ON inventory_logs(reference_id)
  WHERE reference_id IS NOT NULL;

-- ============================================================
-- TABLE: notification_logs
-- Records every notification sent by the system
-- ============================================================
CREATE TABLE IF NOT EXISTS notification_logs (
  id            UUID         PRIMARY KEY DEFAULT gen_random_uuid(),
  type          VARCHAR(50)  NOT NULL CHECK (type IN ('email','slack','webhook')),
  event         VARCHAR(100) NOT NULL,
  recipient     VARCHAR(255),
  subject       VARCHAR(500),
  body          TEXT,
  status        VARCHAR(50)  NOT NULL DEFAULT 'sent'
                  CHECK (status IN ('sent','failed','pending')),
  error_message TEXT,
  created_at    TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_notif_logs_type       ON notification_logs(type);
CREATE INDEX IF NOT EXISTS idx_notif_logs_event      ON notification_logs(event);
CREATE INDEX IF NOT EXISTS idx_notif_logs_created_at ON notification_logs(created_at DESC);

-- ============================================================
-- TRIGGER FUNCTION: auto-update updated_at timestamp
-- ============================================================
CREATE OR REPLACE FUNCTION fn_set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_products_updated_at
  BEFORE UPDATE ON products
  FOR EACH ROW EXECUTE FUNCTION fn_set_updated_at();

CREATE TRIGGER trg_orders_updated_at
  BEFORE UPDATE ON orders
  FOR EACH ROW EXECUTE FUNCTION fn_set_updated_at();

-- ============================================================
-- FUNCTION: fn_update_stock
-- Atomically adjusts stock for a single product.
-- Uses SELECT ... FOR UPDATE to serialize concurrent writes
-- and prevent race conditions under high load.
--
-- Parameters:
--   p_product_id     - UUID of the product
--   p_quantity_change - positive = add, negative = remove
--   p_action         - audit action label
--   p_reference_type - 'order' | 'manual' | 'adjustment' | 'return'
--   p_reference_id   - optional FK to the source record
--   p_performed_by   - who/what triggered the change
--   p_notes          - free-text context
--
-- Returns: success flag, message, before/after quantities,
--          and whether the product is now below threshold
-- ============================================================
CREATE OR REPLACE FUNCTION fn_update_stock(
  p_product_id      UUID,
  p_quantity_change INTEGER,
  p_action          VARCHAR(50),
  p_reference_type  VARCHAR(50)  DEFAULT 'manual',
  p_reference_id    UUID         DEFAULT NULL,
  p_performed_by    VARCHAR(255) DEFAULT 'system',
  p_notes           TEXT         DEFAULT NULL
) RETURNS TABLE(
  success          BOOLEAN,
  message          VARCHAR(500),
  quantity_before  INTEGER,
  quantity_after   INTEGER,
  is_low_stock     BOOLEAN
) AS $$
DECLARE
  v_product        products%ROWTYPE;
  v_qty_before     INTEGER;
  v_qty_after      INTEGER;
BEGIN
  -- Row-level lock prevents concurrent over-selling
  SELECT * INTO v_product
  FROM products
  WHERE id = p_product_id AND is_active = true
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN QUERY SELECT
      false,
      'Product not found or inactive'::VARCHAR(500),
      0, 0, false;
    RETURN;
  END IF;

  v_qty_before := v_product.quantity;
  v_qty_after  := v_product.quantity + p_quantity_change;

  IF v_qty_after < 0 THEN
    RETURN QUERY SELECT
      false,
      format(
        'Insufficient stock. Available: %s, Requested: %s',
        v_qty_before,
        ABS(p_quantity_change)
      )::VARCHAR(500),
      v_qty_before,
      v_qty_before,
      false;
    RETURN;
  END IF;

  UPDATE products
  SET quantity = v_qty_after
  WHERE id = p_product_id;

  INSERT INTO inventory_logs (
    product_id, product_sku, action,
    quantity_change, quantity_before, quantity_after,
    reference_type, reference_id, performed_by, notes
  ) VALUES (
    p_product_id, v_product.sku, p_action,
    p_quantity_change, v_qty_before, v_qty_after,
    p_reference_type, p_reference_id, p_performed_by, p_notes
  );

  RETURN QUERY SELECT
    true,
    'Stock updated successfully'::VARCHAR(500),
    v_qty_before,
    v_qty_after,
    (v_qty_after <= v_product.low_stock_threshold);
END;
$$ LANGUAGE plpgsql;

-- ============================================================
-- FUNCTION: fn_process_order
-- Processes a complete order atomically.
-- If any item's stock update fails, the entire transaction
-- rolls back via RAISE EXCEPTION, leaving no partial state.
--
-- Call this AFTER inserting the order header and order_items.
-- ============================================================
CREATE OR REPLACE FUNCTION fn_process_order(
  p_order_id UUID
) RETURNS TABLE(
  success             BOOLEAN,
  message             VARCHAR(500),
  low_stock_products  JSONB
) AS $$
DECLARE
  v_item           order_items%ROWTYPE;
  v_result         RECORD;
  v_low_stock_list JSONB := '[]'::JSONB;
  v_total          DECIMAL(10,2) := 0;
BEGIN
  FOR v_item IN
    SELECT * FROM order_items WHERE order_id = p_order_id
  LOOP
    SELECT * INTO v_result
    FROM fn_update_stock(
      v_item.product_id,
      -v_item.quantity,
      'order_fulfilled',
      'order',
      p_order_id,
      'order_system',
      format('Fulfilled by order %s', p_order_id)
    );

    IF NOT v_result.success THEN
      RAISE EXCEPTION 'Order item failed [sku=%]: %',
        v_item.sku, v_result.message;
    END IF;

    v_total := v_total + v_item.subtotal;

    IF v_result.is_low_stock THEN
      v_low_stock_list := v_low_stock_list ||
        jsonb_build_object(
          'sku', v_item.sku,
          'quantity_after', v_result.quantity_after
        );
    END IF;
  END LOOP;

  UPDATE orders
  SET status = 'confirmed', total_amount = v_total
  WHERE id = p_order_id;

  RETURN QUERY SELECT
    true,
    'Order processed successfully'::VARCHAR(500),
    v_low_stock_list;

EXCEPTION WHEN OTHERS THEN
  UPDATE orders SET status = 'cancelled' WHERE id = p_order_id;
  RETURN QUERY SELECT
    false,
    SQLERRM::VARCHAR(500),
    '[]'::JSONB;
END;
$$ LANGUAGE plpgsql;

-- ============================================================
-- VIEW: v_low_stock_products
-- Convenience view used by the monitoring workflow
-- ============================================================
CREATE OR REPLACE VIEW v_low_stock_products AS
SELECT
  id,
  sku,
  name,
  category,
  quantity,
  low_stock_threshold,
  (low_stock_threshold - quantity) AS units_short,
  price,
  updated_at
FROM products
WHERE is_active = true
  AND quantity <= low_stock_threshold
ORDER BY (low_stock_threshold - quantity) DESC, sku;

-- ============================================================
-- VIEW: v_order_summary
-- Full order with item details in one query
-- ============================================================
CREATE OR REPLACE VIEW v_order_summary AS
SELECT
  o.id          AS order_id,
  o.order_number,
  o.customer_name,
  o.customer_email,
  o.status,
  o.total_amount,
  o.notes,
  o.created_at,
  o.updated_at,
  jsonb_agg(
    jsonb_build_object(
      'product_id',   oi.product_id,
      'sku',          oi.sku,
      'product_name', oi.product_name,
      'quantity',     oi.quantity,
      'unit_price',   oi.unit_price,
      'subtotal',     oi.subtotal
    ) ORDER BY oi.created_at
  ) AS items
FROM orders o
JOIN order_items oi ON oi.order_id = o.id
GROUP BY o.id;
