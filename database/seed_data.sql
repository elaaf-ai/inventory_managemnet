-- ============================================================
-- INVENTORY MANAGEMENT SYSTEM - Seed / Demo Data
-- ============================================================
-- Run AFTER schema.sql to populate the database with sample
-- data useful for testing all n8n workflow endpoints.
-- ============================================================

-- ============================================================
-- Sample Products
-- ============================================================
INSERT INTO products (sku, name, description, category, price, quantity, low_stock_threshold)
VALUES
  ('ELEC-001', 'Wireless Bluetooth Headphones',
   'Over-ear noise-cancelling headphones with 30hr battery',
   'Electronics', 89.99, 45, 10),

  ('ELEC-002', 'USB-C Fast Charger 65W',
   'Universal GaN charger compatible with laptops and phones',
   'Electronics', 34.99, 8, 15),

  ('ELEC-003', 'Mechanical Keyboard TKL',
   'Tenkeyless layout with Cherry MX Blue switches',
   'Electronics', 129.99, 22, 10),

  ('OFFICE-001', 'Ergonomic Office Chair',
   'Lumbar support mesh chair with adjustable armrests',
   'Office Furniture', 299.99, 5, 5),

  ('OFFICE-002', 'Standing Desk Converter',
   'Height-adjustable desktop riser, holds up to 35 lbs',
   'Office Furniture', 149.99, 12, 8),

  ('CLOTH-001', 'Classic Cotton T-Shirt (M)',
   '100% organic cotton, pre-shrunk',
   'Clothing', 24.99, 100, 20),

  ('CLOTH-002', 'Slim Fit Jeans (32x30)',
   'Stretch denim, dark wash',
   'Clothing', 59.99, 3, 10),

  ('BOOK-001', 'Clean Code by Robert Martin',
   'A handbook of agile software craftsmanship',
   'Books', 39.99, 30, 5),

  ('BOOK-002', 'The Pragmatic Programmer',
   '20th anniversary edition',
   'Books', 44.99, 18, 5),

  ('HOME-001', 'Stainless Steel Water Bottle 32oz',
   'Double-wall vacuum insulated, keeps cold 24hr / hot 12hr',
   'Home & Kitchen', 29.99, 60, 15)
ON CONFLICT (sku) DO NOTHING;

-- ============================================================
-- Sample Order (fully confirmed, stock already reduced)
-- ============================================================
WITH new_order AS (
  INSERT INTO orders (order_number, customer_name, customer_email, status, total_amount, notes)
  VALUES ('ORD-2026-0001', 'Alice Johnson', 'alice@example.com', 'confirmed', 214.97,
          'Express shipping requested')
  RETURNING id
),
inserted_items AS (
  INSERT INTO order_items (order_id, product_id, sku, product_name, quantity, unit_price)
  SELECT
    no.id,
    p.id,
    p.sku,
    p.name,
    qty,
    p.price
  FROM new_order no
  CROSS JOIN (
    VALUES
      ('ELEC-001', 2),
      ('BOOK-001', 1)
  ) AS v(v_sku, qty)
  JOIN products p ON p.sku = v.v_sku
  RETURNING order_id, product_id, sku, quantity, unit_price
)
-- Log the stock movements for this seed order
INSERT INTO inventory_logs
  (product_id, product_sku, action, quantity_change,
   quantity_before, quantity_after, reference_type, performed_by, notes)
SELECT
  ii.product_id,
  ii.sku,
  'order_fulfilled',
  -ii.quantity,
  p.quantity + ii.quantity,   -- before
  p.quantity,                  -- after (current)
  'order',
  'seed_script',
  'Demo order ORD-2026-0001'
FROM inserted_items ii
JOIN products p ON p.id = ii.product_id;

-- ============================================================
-- Sample Pending Order (stock NOT yet deducted)
-- ============================================================
WITH new_order AS (
  INSERT INTO orders (order_number, customer_name, customer_email, status, notes)
  VALUES ('ORD-2026-0002', 'Bob Smith', 'bob@example.com', 'pending',
          'Will confirm after payment verification')
  RETURNING id
)
INSERT INTO order_items (order_id, product_id, sku, product_name, quantity, unit_price)
SELECT
  no.id,
  p.id,
  p.sku,
  p.name,
  qty,
  p.price
FROM new_order no
CROSS JOIN (
  VALUES
    ('CLOTH-001', 3),
    ('HOME-001',  1)
) AS v(v_sku, qty)
JOIN products p ON p.sku = v.v_sku;

-- ============================================================
-- Verify seed data
-- ============================================================
DO $$
BEGIN
  RAISE NOTICE '=== Seed Complete ===';
  RAISE NOTICE 'Products inserted: %', (SELECT COUNT(*) FROM products);
  RAISE NOTICE 'Orders inserted:   %', (SELECT COUNT(*) FROM orders);
  RAISE NOTICE 'Order items:       %', (SELECT COUNT(*) FROM order_items);
  RAISE NOTICE 'Low stock items:   %', (SELECT COUNT(*) FROM v_low_stock_products);
END $$;
