# Deployment Guide — Inventory Management System

This guide walks a junior developer through setting up the complete
system from zero. Follow each section in order.

---

## Prerequisites

| Tool            | Version     | Why                          |
|-----------------|-------------|------------------------------|
| n8n             | ≥ 1.40      | Workflow engine              |
| PostgreSQL      | ≥ 13        | Primary database             |
| Node.js         | ≥ 18 LTS    | Runs n8n locally             |
| Docker (optional) | any       | Easiest way to run n8n + PG  |

---

## Step 1 — Spin Up the Database

### Option A: Docker (Recommended for quick start)

```bash
docker run -d \
  --name inventory-pg \
  -e POSTGRES_DB=inventory_db \
  -e POSTGRES_USER=inventory_user \
  -e POSTGRES_PASSWORD=change_me_in_prod \
  -p 5432:5432 \
  postgres:16-alpine
```

### Option B: Existing PostgreSQL

Create a dedicated database and user:

```sql
CREATE DATABASE inventory_db;
CREATE USER inventory_user WITH ENCRYPTED PASSWORD 'change_me_in_prod';
GRANT ALL PRIVILEGES ON DATABASE inventory_db TO inventory_user;
\c inventory_db
GRANT ALL ON SCHEMA public TO inventory_user;
```

### Apply the Schema

```bash
psql -h localhost -U inventory_user -d inventory_db -f database/schema.sql
```

### (Optional) Load Sample Data

```bash
psql -h localhost -U inventory_user -d inventory_db -f database/seed_data.sql
```

---

## Step 2 — Start n8n

### Option A: Docker Compose (Recommended)

Create `docker-compose.yml` in your project root:

```yaml
version: '3.8'
services:
  postgres:
    image: postgres:16-alpine
    environment:
      POSTGRES_DB: inventory_db
      POSTGRES_USER: inventory_user
      POSTGRES_PASSWORD: change_me_in_prod
    volumes:
      - pg_data:/var/lib/postgresql/data
      - ./database:/docker-entrypoint-initdb.d   # auto-runs schema.sql
    ports:
      - "5432:5432"

  n8n:
    image: n8nio/n8n:latest
    ports:
      - "5678:5678"
    environment:
      - DB_TYPE=postgresdb
      - DB_POSTGRESDB_HOST=postgres
      - DB_POSTGRESDB_PORT=5432
      - DB_POSTGRESDB_DATABASE=n8n
      - DB_POSTGRESDB_USER=inventory_user
      - DB_POSTGRESDB_PASSWORD=change_me_in_prod
      - N8N_BASIC_AUTH_ACTIVE=true
      - N8N_BASIC_AUTH_USER=admin
      - N8N_BASIC_AUTH_PASSWORD=change_me_in_prod
      - N8N_WEBHOOK_BASE_URL=http://localhost:5678
      - ADMIN_EMAIL=admin@yourcompany.com
      - SLACK_CHANNEL=#inventory-alerts
      - SMTP_FROM_EMAIL=inventory@yourcompany.com
    volumes:
      - n8n_data:/home/node/.n8n
    depends_on:
      - postgres

volumes:
  pg_data:
  n8n_data:
```

```bash
docker-compose up -d
```

### Option B: Local npm install

```bash
npm install -g n8n
export N8N_WEBHOOK_BASE_URL=http://localhost:5678
n8n start
```

n8n will be available at **http://localhost:5678**

---

## Step 3 — Configure Credentials in n8n

Open n8n → **Credentials** (left sidebar) → **Add Credential**

### 3a. PostgreSQL Credential

- **Type:** Postgres
- **Name:** `Inventory DB`  ← must match exactly
- **Host:** `localhost` (or `postgres` if using Docker Compose)
- **Port:** `5432`
- **Database:** `inventory_db`
- **User:** `inventory_user`
- **Password:** `change_me_in_prod`
- **SSL:** Off (enable in production with your cert)

After saving, copy the **Credential ID** shown in the URL.

### 3b. SMTP Credential (for email alerts)

- **Type:** SMTP
- **Name:** `SMTP Connection`  ← must match exactly
- **Host:** Your SMTP server (e.g. `smtp.gmail.com`)
- **Port:** `587`
- **User/Password:** Your email credentials
- **TLS:** Enabled

For Gmail, use an **App Password** (not your normal password).

### 3c. Slack Credential (optional)

- **Type:** Slack API
- **Name:** `Slack API`  ← must match exactly
- Create a Slack App at https://api.slack.com/apps
- Grant scopes: `chat:write`, `chat:write.public`
- Copy the **Bot Token** (starts with `xoxb-`)
- Add it as the credential

---

## Step 4 — Update Credential IDs in Workflow Files

Each `Postgres`, `Email`, and `Slack` node contains a placeholder:
```json
"credentials": {
  "postgres": { "id": "POSTGRES_CREDENTIAL_ID", "name": "Inventory DB" }
}
```

Replace `POSTGRES_CREDENTIAL_ID` with the actual ID from Step 3a.
Replace `SMTP_CREDENTIAL_ID` with the actual ID from Step 3b.
Replace `SLACK_CREDENTIAL_ID` with the actual ID from Step 3c.

You can do this with a find-and-replace across all JSON files:

```bash
# Linux/Mac
sed -i 's/POSTGRES_CREDENTIAL_ID/YOUR_ACTUAL_ID/g' workflows/*.json
sed -i 's/SMTP_CREDENTIAL_ID/YOUR_ACTUAL_SMTP_ID/g' workflows/*.json
sed -i 's/SLACK_CREDENTIAL_ID/YOUR_ACTUAL_SLACK_ID/g' workflows/*.json
```

---

## Step 5 — Import Workflows

1. Open n8n → **Workflows** → **Import from File**
2. Import in this order:
   1. `workflows/04_notification.json`  (imported first because others call it)
   2. `workflows/01_product_management.json`
   3. `workflows/02_order_processing.json`
   4. `workflows/03_inventory_monitoring.json`

After importing each:
- Click **Save**
- Click the **Activate** toggle (top right) to enable the webhook URLs

---

## Step 6 — Configure Environment Variables

The workflows reference `$env.VARIABLE_NAME`. Set these in n8n:

**n8n → Settings → Environment Variables** (or via `docker-compose.yml`):

| Variable               | Example Value                      | Purpose                       |
|------------------------|------------------------------------|-------------------------------|
| `N8N_WEBHOOK_BASE_URL` | `https://n8n.yourcompany.com`      | Base for internal HTTP calls  |
| `ADMIN_EMAIL`          | `admin@yourcompany.com`            | Receives error/alert emails   |
| `SLACK_CHANNEL`        | `#inventory-alerts`                | Default Slack channel         |
| `SMTP_FROM_EMAIL`      | `inventory@yourcompany.com`        | Sender address for emails     |

---

## Step 7 — Verify the Setup

Run these curl commands to confirm everything works end-to-end:

```bash
BASE=http://localhost:5678/webhook/inventory

# 1. Create a test product
curl -s -X POST "$BASE/products" \
  -H "Content-Type: application/json" \
  -d '{"name":"Test Widget","sku":"TEST-001","price":9.99,"quantity":50,"category":"Test"}' | jq .

# 2. List products
curl -s "$BASE/products?limit=5" | jq .data.pagination

# 3. Place an order
curl -s -X POST "$BASE/orders" \
  -H "Content-Type: application/json" \
  -d '{"customer_name":"Test User","items":[{"sku":"TEST-001","quantity":2}]}' | jq .

# 4. Stock report
curl -s "$BASE/stock/report" | jq .data.summary

# 5. Manual stock adjustment
curl -s -X POST "$BASE/stock/adjust" \
  -H "Content-Type: application/json" \
  -d '{"sku":"TEST-001","quantity_change":-5,"reason":"damaged","notes":"QA found defects"}' | jq .
```

All should return `"success": true`.

---

## Step 8 — Production Checklist

### Security
- [ ] Enable HTTPS (TLS) on your n8n instance
- [ ] Add `X-API-Key` header authentication to all webhooks
- [ ] Change all default passwords
- [ ] Store credentials in n8n's encrypted credential store (not env vars for secrets)
- [ ] Enable PostgreSQL SSL (`sslmode=require`)
- [ ] Restrict database user permissions to minimum required
- [ ] Set `N8N_BASIC_AUTH_ACTIVE=true` with a strong password

### Reliability
- [ ] Set up PostgreSQL daily backups (pg_dump)
- [ ] Enable n8n execution logging to external storage
- [ ] Configure `EXECUTIONS_DATA_PRUNE=true` with retention policy
- [ ] Set up uptime monitoring on webhook `/healthz` endpoint
- [ ] Test the daily scheduled job manually before going live

### Performance
- [ ] Set `DB_POSTGRESDB_POOL_SIZE=10` (or higher for production)
- [ ] Add `pg_stat_statements` extension for query monitoring
- [ ] Review `EXPLAIN ANALYZE` for the most-called queries
- [ ] Index the `inventory_logs` table if you have > 100k rows

---

## Troubleshooting

### "Credential not found"
Make sure the credential `name` in the workflow JSON matches exactly what
you named it in n8n Credentials. Names are case-sensitive.

### Webhook returns 404
The workflow must be **Activated** (not just saved). Check the toggle.

### "relation does not exist" from Postgres
You haven't run `schema.sql` yet, or ran it against the wrong database.
Check: `\dt` inside psql — you should see `products`, `orders`, etc.

### Emails not sending
Test your SMTP credential with a **Send Email** test inside n8n Credentials.
For Gmail, ensure you are using an App Password and have 2FA enabled.

### Scheduled workflow not running
Verify the workflow is **Active**. n8n runs schedules only for active workflows.
You can manually trigger a test run from the workflow editor.
