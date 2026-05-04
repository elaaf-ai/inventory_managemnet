# Node-by-Node Explanation — Inventory Management System

This document walks through every node in each workflow and explains
what it does and why it exists. It is written for junior developers
who are learning n8n for the first time.

---

## How to Read This Document

Each section covers one workflow. Nodes are listed in execution order.
Each entry answers three questions:

- **What it does** — the technical action
- **Why it exists** — the business or engineering reason
- **Key config** — the most important parameter to understand

---

## Workflow 01 — Product Management

This workflow is the product catalog API. It has four independent entry
points (webhook triggers), each handling one CRUD operation.

---

### Path A: Create Product (POST /inventory/products)

#### `Webhook: Create Product`
- **What:** Listens for HTTP POST requests on the `/inventory/products` path.
- **Why:** This is the API entry point. Any external system (frontend, mobile app, ERP) POSTs a product here to add it to inventory.
- **Key config:** `responseMode: responseNode` — this tells n8n to wait for a downstream "Respond to Webhook" node to send the HTTP response, giving us full control over the response body and status code.

#### `Code: Validate Create Input`
- **What:** Reads the request body and checks that `name`, `sku`, `price`, and `quantity` are present and of the correct type. Returns `_error: true` with a list of messages if validation fails.
- **Why:** Never trust user input. Catching bad data here prevents cryptic database errors later. This is your first line of defense.
- **Key config:** The `_error` flag is a convention used throughout all workflows — it lets the next IF node route between the happy path and the error path.

#### `IF: Create Input Valid?`
- **What:** Checks if `_error === true`.
- **Why:** Branches the execution. If validation failed, we respond immediately with a 400. If it passed, we continue.
- **Key config:** Output 0 = true branch (error), Output 1 = false branch (valid). In n8n, the top output is always "true" for IF nodes.

#### `Postgres: Check SKU Exists`
- **What:** Runs `SELECT id FROM products WHERE sku = $1` to see if the SKU is already taken.
- **Why:** SKUs must be unique (enforced by database constraint), but checking *before* the INSERT lets us return a clean 409 Conflict response instead of a raw PostgreSQL error.
- **Key config:** Uses a parameterized query (`$1`) to prevent SQL injection.

#### `IF: SKU Already Exists?`
- **What:** Checks if the previous SELECT returned any rows. If `$input.all().length > 0`, the SKU is taken.
- **Why:** Route to conflict response vs. proceed with insert.

#### `Postgres: Insert Product`
- **What:** Runs `INSERT INTO products ... RETURNING *` to create the product row.
- **Why:** `RETURNING *` gives us back the newly created row (including the auto-generated UUID) without a separate SELECT query.
- **Key config:** Uses `$('Code: Validate Create Input').first().json.fieldName` to reference the validated data from an earlier node, not from `$json` which would reference the previous node (the IF node's output).

#### `Postgres: Log Product Created`
- **What:** Inserts a row into `inventory_logs` recording that the product was created and its initial stock quantity.
- **Why:** Every stock movement must be auditable. This is your paper trail for compliance, debugging, and reporting.

#### `Respond: Product Created`
- **What:** Sends an HTTP 201 response with the new product data as JSON.
- **Why:** The client needs to know the operation succeeded and receive the generated `id` for future API calls.

---

### Path B: List Products (GET /inventory/products)

#### `Webhook: List Products`
- **What:** Listens for HTTP GET requests.
- **Why:** Read operations use GET; they do not modify state.

#### `Code: Build List Query`
- **What:** Reads optional query parameters (`category`, `low_stock`, `search`, `page`, `limit`) and dynamically builds a parameterized SQL query.
- **Why:** Dynamic queries must be built carefully. Using `$1`, `$2`... placeholders with a `params` array prevents SQL injection even when the query structure changes at runtime. The code also enforces safe limits (max 100 per page) to prevent accidentally dumping the entire database.

#### `Postgres: Fetch Products` + `Postgres: Count Products`
- **What:** These two nodes run in parallel (both connected from the same Code node). One fetches the page of products, the other counts the total for pagination.
- **Why:** Running them in parallel saves time. You need both pieces to build a proper paginated response.

#### `Code: Format Product List`
- **What:** Combines the results from both Postgres nodes into a single response shape with a `pagination` object.
- **Why:** The client needs `total`, `page`, `limit`, and `total_pages` to render pagination controls. This node assembles all of that.

---

### Path C: Update Product (PUT /inventory/products/update)

#### `Code: Validate Update Input`
- **What:** Validates that `id` is present. Then dynamically builds a `SET` clause from only the fields that were provided.
- **Why:** This implements PATCH-style updates — only the fields you send get updated. Unmentioned fields keep their current values. The dynamic SQL building happens in JavaScript, then the resulting query and params array are passed to the Postgres node.

#### `Postgres: Update Product`
- **What:** Executes the dynamically built `UPDATE ... RETURNING *`.
- **Why:** `AND is_active = true` in the WHERE clause prevents accidentally "updating" a soft-deleted product. `RETURNING *` gives back the updated row.

#### `IF: Product Found for Update?`
- **What:** Checks if the UPDATE affected any row (i.e., the product existed).
- **Why:** An UPDATE on a non-existent ID silently does nothing in SQL. We must explicitly check `RETURNING` results to detect "not found".

---

### Path D: Delete Product (DELETE /inventory/products/delete)

#### `Postgres: Check Product & Active Orders`
- **What:** Joins `products` → `order_items` → `orders` to count how many active orders reference this product.
- **Why:** You must not delete a product that is currently part of an in-flight order. Deleting it would break order history and foreign key integrity.

#### `IF: Has Active Orders?`
- **What:** If `active_order_count > 0`, block the deletion.
- **Why:** Business rule: you can only delete (deactivate) products that have no pending/confirmed/shipped orders.

#### `Postgres: Soft Delete Product`
- **What:** Sets `is_active = false` rather than running a hard DELETE.
- **Why:** Soft deletes preserve data integrity. Order history, inventory logs, and analytics all still work. Hard deletes would cascade-break foreign key relationships and destroy history.

---

## Workflow 02 — Order Processing

This workflow handles the lifecycle of customer orders. The most critical
part is the **atomic stock deduction** that prevents overselling.

---

### `Code: Validate Order Input`

- **What:** Validates `customer_name` and the `items` array. Also generates a unique `order_number` using timestamp + random suffix.
- **Why:** Order numbers must be human-readable, unique, and not just UUIDs. The format `ORD-YYYYMMDD-HHMMSS-RAND` is chronologically sortable.

### `Postgres: Check Stock Availability`

- **What:** Uses PostgreSQL's `UNNEST` to check all requested SKUs in a single query.
- **Why:** Instead of looping and running one query per item (N+1 problem), this batches all checks into one round-trip. Returns `stock_status` for each item: `ok`, `insufficient_stock`, or `inactive`.
- **Key config:** The `UNNEST($1::text[], $2::integer[])` pattern unpacks JavaScript arrays into SQL rows — an advanced but important pattern for batch operations.

### `Code: Evaluate Stock Status`

- **What:** Examines every row returned by the stock check. If any item is not `ok`, collects all the error messages into one array and sets `_stock_ok: false`.
- **Why:** You want to tell the customer *all* items that have problems in one response, not fail on the first item and make them retry multiple times.

### `Postgres: Insert Order Header`

- **What:** Creates the `orders` row with status `pending`.
- **Why:** Status starts as `pending`. It only becomes `confirmed` after `fn_process_order` successfully deducts all stock. This gives us a clean rollback state.

### `Code: Build Items INSERT`

- **What:** Builds a single multi-row INSERT for all order items using dynamic value placeholders.
- **Why:** One SQL INSERT for N items is dramatically faster than N separate inserts, and executes as a single atomic operation.

### `Postgres: Process Order (Atomic)`

- **What:** Calls the PostgreSQL function `fn_process_order(order_id)`.
- **Why:** This is the heart of the system. The function:
  1. Loops through every order item
  2. Calls `fn_update_stock` for each one, which locks the row (`FOR UPDATE`) before changing it
  3. If any item fails, `RAISE EXCEPTION` triggers a full transaction rollback — the order is cancelled and no stock is changed
  4. Only if all items succeed does it set the order status to `confirmed` and calculate the total

  This two-phase approach (insert order header first, then process atomically) prevents race conditions where two concurrent orders could both "succeed" for the last unit in stock.

### `Code: Check Low Stock After Order`

- **What:** Reads the `low_stock_products` JSONB returned by `fn_process_order`.
- **Why:** The database function knows which products just crossed their threshold. We surface this here to decide whether to fire an alert.

### `HTTP: Send Low Stock Alert`

- **What:** Calls the Notification Workflow's webhook with a POST request.
- **Why:** Decoupling — the Order workflow should not contain notification logic. By calling the Notification workflow's webhook, we keep concerns separate. If you change your notification strategy, you only touch Workflow 04.

---

## Workflow 03 — Inventory Monitoring

This workflow runs both on a schedule and on demand.

---

### `Schedule: Daily Stock Check (8 AM)`

- **What:** n8n's cron-based trigger. Fires at 08:00 every day.
- **Why:** Proactive alerting. Instead of waiting for an order to reveal low stock, this checks the entire catalog daily.
- **Key config:** `0 8 * * *` is standard cron syntax: minute 0, hour 8, every day.

### `Postgres: Fetch Low Stock Products`

- **What:** Queries the `v_low_stock_products` view.
- **Why:** The view centralises the low-stock logic (quantity <= threshold). Reusing a view means if you change the definition, all workflows automatically pick it up.

### `IF: Any Low Stock Items?`

- **What:** Checks if the query returned any rows.
- **Why:** We only send alerts when there is actually something to report. Sending an "all clear" email every day at 8 AM would be noise — so we route to a lightweight health-check log instead.

### `Code: Format Low Stock Alert`

- **What:** Builds a human-readable email/Slack message body. Separates out-of-stock (critical) items from merely low-stock items.
- **Why:** A well-formatted alert is actionable. A dump of JSON is not.

### Stock Report Parallel Queries (Webhook: Manual Stock Report)

When the report endpoint is hit, four Postgres queries run in parallel:
1. **By category** — breakdown of stock value and count per category
2. **Summary stats** — headline numbers (total value, out-of-stock count)
3. **Low stock list** — which products need reordering
4. **Activity last 30 days** — movement trends by action type

Running them in parallel cuts response time to the speed of the slowest
query rather than the sum of all four.

### `Postgres: Apply Stock Adjustment`

- **What:** Calls `fn_update_stock` directly.
- **Why:** This reuses the same atomic function used by order processing, ensuring stock adjustments get proper `FOR UPDATE` locking and automatic audit logging — no special-case code.

---

## Workflow 04 — Notification Hub

This workflow is a reusable internal service. All other workflows call it
via HTTP Request rather than containing notification logic themselves.

---

### `Switch: Notification Channel`

- **What:** Routes execution based on `type` field: `email`, `slack`, or `both`.
- **Why:** Switch nodes are cleaner than nested IF nodes for 3+ branches. Each branch leads to the appropriate delivery node(s).

### `Email: Send Notification`

- **What:** n8n's built-in SMTP email node. Reads `recipient`, `subject`, and `body` from the input.
- **Why:** Delivers email alerts via your SMTP server. The footer `"Do not reply"` line is added here in the node, not in the caller — keeping notification formatting centralised.

### `Slack: Send Notification`

- **What:** n8n's built-in Slack node. Posts to the configured channel using Markdown formatting.
- **Why:** Slack's `mrkdwn: true` option renders `*bold*` text, making the subject line stand out in the channel.

### `Merge: Combine Notification Results`

- **What:** Waits for all active delivery branches to complete before continuing.
- **Why:** When `type: "both"`, two parallel deliveries run. The Merge node ensures the logging step only runs once, after both have completed.

### `Postgres: Log Notification`

- **What:** Records every notification in `notification_logs`.
- **Why:** You need to know what was sent, to whom, and when. This table can be queried to prove compliance, debug missed alerts, and see notification history.

### `Error Trigger` + `Code: Capture Notification Failure` + `Postgres: Log Notification Failure`

- **What:** If email or Slack delivery throws an exception (bad credentials, network timeout), the Error Trigger fires. The failure is logged to `notification_logs` with `status: 'failed'` and the error message.
- **Why:** A failed notification should not silently disappear. Logging it means an admin can query `SELECT * FROM notification_logs WHERE status = 'failed'` and diagnose the problem.

---

## General Patterns Used Throughout

### Parameterized Queries (`$1`, `$2`)

Every SQL query uses numbered placeholders and a `queryReplacement` array
rather than string interpolation. This prevents SQL injection — a critical
security requirement when user-supplied data is in the query.

### Soft Deletes (`is_active = false`)

Products are never hard-deleted. This preserves referential integrity
with `order_items` and `inventory_logs` and allows historical queries
to still return accurate data.

### `FOR UPDATE` Row Locking in Functions

Both `fn_update_stock` and `fn_process_order` use `SELECT ... FOR UPDATE`
before modifying a product's quantity. This serialises concurrent writes
to the same product row, preventing two simultaneous orders from both
seeing "5 in stock" and both successfully ordering 5.

### Internal HTTP Calls Between Workflows

Workflows call each other via n8n webhook URLs rather than sharing code.
This follows the microservices principle: each workflow is independently
deployable and testable. The trade-off is a small additional latency for
the extra HTTP hop, which is negligible for this use case.

### Unified `_error` Flag Convention

Every Code validation node returns `{ _error: true/false, ... }`.
This means every IF node after validation has an identical structure,
making the workflows easy to read and debug.
