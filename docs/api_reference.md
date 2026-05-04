# API Reference — Inventory Management System

All endpoints are n8n Webhook URLs. Replace `{BASE_URL}` with your n8n
instance's base URL (e.g. `https://n8n.yourcompany.com`).

**Base path:** `{BASE_URL}/webhook/inventory/`

---

## Authentication

This implementation uses n8n's built-in webhook authentication. To add
API key authentication, enable **Header Auth** on each webhook node and
pass `X-API-Key: <your-key>` in all requests.

---

## 1. Product Management

### Create Product

```
POST {BASE_URL}/webhook/inventory/products
Content-Type: application/json
```

**Request Body**

| Field                 | Type    | Required | Description                         |
|-----------------------|---------|----------|-------------------------------------|
| `name`                | string  | Yes      | Product display name                |
| `sku`                 | string  | Yes      | Stock-keeping unit (auto uppercased) |
| `price`               | number  | Yes      | Unit price (≥ 0)                    |
| `quantity`            | integer | Yes      | Initial stock count (≥ 0)           |
| `category`            | string  | No       | Default: `"Uncategorized"`          |
| `description`         | string  | No       | Free-text description               |
| `low_stock_threshold` | integer | No       | Alert threshold, default `10`       |

**Success Response — 201**
```json
{
  "success": true,
  "statusCode": 201,
  "message": "Product created successfully",
  "data": {
    "id": "uuid",
    "sku": "ELEC-001",
    "name": "Wireless Headphones",
    "category": "Electronics",
    "price": 89.99,
    "quantity": 45,
    "low_stock_threshold": 10,
    "is_active": true,
    "created_at": "2026-05-04T08:00:00Z",
    "updated_at": "2026-05-04T08:00:00Z"
  }
}
```

**Error Responses**

| Code | Reason                             |
|------|------------------------------------|
| 400  | Missing or invalid fields          |
| 409  | SKU already exists                 |

---

### List Products

```
GET {BASE_URL}/webhook/inventory/products
```

**Query Parameters**

| Parameter   | Type    | Description                                    |
|-------------|---------|------------------------------------------------|
| `category`  | string  | Filter by exact category name                  |
| `low_stock` | boolean | `true` — return only items at/below threshold  |
| `search`    | string  | Full-text search on name or SKU (ILIKE)        |
| `page`      | integer | Page number (1-based), default `1`             |
| `limit`     | integer | Items per page (1-100), default `20`           |

**Success Response — 200**
```json
{
  "success": true,
  "statusCode": 200,
  "data": {
    "products": [ { ...product } ],
    "pagination": {
      "total": 50,
      "page": 1,
      "limit": 20,
      "total_pages": 3
    }
  }
}
```

---

### Update Product

```
PUT {BASE_URL}/webhook/inventory/products/update
Content-Type: application/json
```

**Request Body** — all fields except `id` are optional (PATCH semantics)

| Field                 | Type    | Required | Description          |
|-----------------------|---------|----------|----------------------|
| `id`                  | UUID    | Yes      | Product UUID         |
| `name`                | string  | No       | New display name     |
| `description`         | string  | No       | New description      |
| `category`            | string  | No       | New category         |
| `price`               | number  | No       | New price (≥ 0)      |
| `low_stock_threshold` | integer | No       | New alert threshold  |

> **Note:** Use the Stock Adjustment endpoint to change `quantity`.

**Success Response — 200**
```json
{
  "success": true,
  "statusCode": 200,
  "message": "Product updated successfully",
  "data": { ...updatedProduct }
}
```

**Error Responses**

| Code | Reason                              |
|------|-------------------------------------|
| 400  | id missing or no fields to update   |
| 404  | Product not found                   |

---

### Delete Product (Soft)

```
DELETE {BASE_URL}/webhook/inventory/products/delete
Content-Type: application/json
```

**Request Body**

| Field | Type | Required | Description  |
|-------|------|----------|--------------|
| `id`  | UUID | Yes      | Product UUID |

**Success Response — 200**
```json
{
  "success": true,
  "statusCode": 200,
  "message": "Product deactivated successfully",
  "data": { "id": "uuid", "sku": "ELEC-001", "name": "..." }
}
```

**Error Responses**

| Code | Reason                                                  |
|------|---------------------------------------------------------|
| 400  | id missing                                              |
| 404  | Product not found                                       |
| 409  | Product has active orders (pending/confirmed/shipped)   |

---

## 2. Order Processing

### Create Order

```
POST {BASE_URL}/webhook/inventory/orders
Content-Type: application/json
```

**Request Body**

| Field            | Type    | Required | Description                 |
|------------------|---------|----------|-----------------------------|
| `customer_name`  | string  | Yes      | Customer full name          |
| `customer_email` | string  | No       | Customer email address      |
| `notes`          | string  | No       | Order-level notes           |
| `items`          | array   | Yes      | One or more order items     |
| `items[].sku`    | string  | Yes      | Product SKU                 |
| `items[].quantity` | integer | Yes   | Units to order (> 0)        |

**Example Request**
```json
{
  "customer_name": "Alice Johnson",
  "customer_email": "alice@example.com",
  "items": [
    { "sku": "ELEC-001", "quantity": 2 },
    { "sku": "BOOK-001", "quantity": 1 }
  ]
}
```

**Success Response — 201**
```json
{
  "success": true,
  "statusCode": 201,
  "message": "Order created and confirmed successfully",
  "data": {
    "order_id": "uuid",
    "order_number": "ORD-20260504-080000-1234",
    "customer_name": "Alice Johnson",
    "status": "confirmed",
    "total_amount": 219.97,
    "items": [
      {
        "sku": "ELEC-001",
        "product_name": "Wireless Bluetooth Headphones",
        "quantity": 2,
        "unit_price": 89.99,
        "subtotal": 179.98
      }
    ]
  }
}
```

**Error Responses**

| Code | Reason                                         |
|------|------------------------------------------------|
| 400  | Validation failed (missing fields)             |
| 422  | Insufficient stock or product inactive/missing |
| 500  | Atomic processing error (auto-rolled back)     |

---

### List Orders

```
GET {BASE_URL}/webhook/inventory/orders
```

**Query Parameters**

| Parameter        | Type   | Description                                       |
|------------------|--------|---------------------------------------------------|
| `status`         | string | `pending`, `confirmed`, `shipped`, `delivered`, `cancelled` |
| `customer_email` | string | Partial email search                              |
| `from_date`      | string | ISO date — filter orders from this date           |
| `to_date`        | string | ISO date — filter orders up to this date          |
| `page`           | integer | Page number (default `1`)                        |
| `limit`          | integer | Items per page (max `50`, default `20`)          |

---

### Get Order Details

```
GET {BASE_URL}/webhook/inventory/orders/details?id={order_uuid}
```

Or by order number:
```
GET {BASE_URL}/webhook/inventory/orders/details?order_number=ORD-20260504-080000-1234
```

---

## 3. Inventory Monitoring

### Stock Report

```
GET {BASE_URL}/webhook/inventory/stock/report
```

Returns a full snapshot including:
- Summary stats (total value, units, out-of-stock count)
- Per-category breakdown
- Low-stock product list
- Inventory activity over the last 30 days

---

### Manual Stock Adjustment

```
POST {BASE_URL}/webhook/inventory/stock/adjust
Content-Type: application/json
```

**Request Body**

| Field             | Type    | Required | Description                                     |
|-------------------|---------|----------|-------------------------------------------------|
| `product_id`      | UUID    | *        | Product UUID (required if `sku` not provided)   |
| `sku`             | string  | *        | Product SKU (required if `product_id` not given)|
| `quantity_change` | integer | Yes      | Positive = add stock; negative = remove stock   |
| `reason`          | string  | Yes      | `stock_take`, `damaged`, `returned`, `adjustment`, `found`, `expired` |
| `notes`           | string  | No       | Free-text context                               |
| `performed_by`    | string  | No       | User/system performing the adjustment           |

**Success Response — 200**
```json
{
  "success": true,
  "statusCode": 200,
  "message": "Stock adjusted successfully",
  "data": {
    "quantity_before": 45,
    "quantity_after": 40,
    "quantity_change": -5,
    "is_low_stock": false
  }
}
```

**Error Responses**

| Code | Reason                         |
|------|--------------------------------|
| 400  | Validation failed              |
| 404  | Product not found              |
| 422  | Would result in negative stock |

---

## 4. Notifications

### Send Notification

```
POST {BASE_URL}/webhook/inventory/notify
Content-Type: application/json
```

This endpoint is primarily called internally by other workflows, but can
also be called directly for testing or external integrations.

**Request Body**

| Field       | Type   | Required | Description                           |
|-------------|--------|----------|---------------------------------------|
| `type`      | string | Yes      | `email`, `slack`, or `both`           |
| `event`     | string | Yes      | Event identifier for logging          |
| `recipient` | string | No       | Email address or Slack channel name   |
| `subject`   | string | *Email   | Email subject line                    |
| `body`      | string | Yes      | Message body text                     |

---

## Standard Error Format

All error responses follow this envelope:

```json
{
  "success": false,
  "statusCode": 4xx | 5xx,
  "error": "Human-readable error title",
  "details": ["list", "of", "specific", "issues"]
}
```

## HTTP Status Code Summary

| Code | Meaning                            |
|------|------------------------------------|
| 200  | OK — request succeeded             |
| 201  | Created — resource created         |
| 400  | Bad Request — validation failed    |
| 404  | Not Found — resource doesn't exist |
| 409  | Conflict — business rule violated  |
| 422  | Unprocessable — logical failure    |
| 500  | Internal Server Error              |
