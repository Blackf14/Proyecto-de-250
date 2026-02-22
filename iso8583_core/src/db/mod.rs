// src/db/mod.rs
use chrono::{DateTime, Utc};
use serde_json::Value;
use sqlx::{postgres::PgPoolOptions, FromRow, PgPool};
use uuid::Uuid;

// =====================
// DB CONNECT
// =====================

pub async fn connect_db(database_url: &str) -> Result<PgPool, sqlx::Error> {
    PgPoolOptions::new()
        .max_connections(5)
        .connect(database_url)
        .await
}

// =====================
// ISO8583 MESSAGES
// =====================

pub async fn insert_message(
    pool: &PgPool,
    direction: &str,
    mti: &str,
    stan: Option<&str>,
    terminal_id: Option<&str>,
    amount_cents: Option<i64>,
    pan_last4: Option<&str>,
    pan_hash: Option<&str>,
    response_code: Option<&str>,
    raw_fields: Value,
) -> Result<Uuid, sqlx::Error> {
    let id = Uuid::new_v4();
    let created_at: DateTime<Utc> = Utc::now();

    sqlx::query(
        r#"
        INSERT INTO iso8583_messages
        (id, direction, mti, stan, terminal_id, amount_cents, pan_last4, pan_hash, response_code, raw_fields, created_at)
        VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)
        "#,
    )
    .bind(id)
    .bind(direction)
    .bind(mti)
    .bind(stan)
    .bind(terminal_id)
    .bind(amount_cents)
    .bind(pan_last4)
    .bind(pan_hash)
    .bind(response_code)
    .bind(raw_fields)
    .bind(created_at)
    .execute(pool)
    .await?;

    Ok(id)
}

// =====================
// DECISIONS (para /decisions)
// =====================

#[derive(Debug, serde::Serialize, serde::Deserialize, FromRow)]
pub struct DecisionView {
    pub request_id: Uuid,
    pub stan: String,
    pub terminal_id: String,
    pub amount_cents: i64,
    pub response_code: String,
    pub decision: String,
    pub reason: Option<String>,
    pub created_at: DateTime<Utc>,
}

pub async fn get_recent_decisions(
    pool: &PgPool,
    limit: i64,
) -> Result<Vec<DecisionView>, sqlx::Error> {
    let rows = sqlx::query_as::<_, DecisionView>(
        r#"
        SELECT
            request_id,
            stan,
            terminal_id,
            amount_cents,
            response_code,
            decision,
            reason,
            created_at
        FROM payment_decisions
        ORDER BY created_at DESC
        LIMIT $1
        "#,
    )
    .bind(limit)
    .fetch_all(pool)
    .await?;

    Ok(rows)
}

// =====================
// WALLET
// =====================

// ✅ lee saldo
pub async fn get_wallet_balance(pool: &PgPool, pan_hash: &str) -> Result<Option<i64>, sqlx::Error> {
    let row =
        sqlx::query_scalar::<_, i64>(r#"SELECT balance_cents FROM wallets WHERE pan_hash = $1"#)
            .bind(pan_hash)
            .fetch_optional(pool)
            .await?;

    Ok(row)
}

// ✅ recarga (upsert + suma)
pub async fn topup_wallet(
    pool: &PgPool,
    pan_hash: &str,
    amount_cents: i64,
) -> Result<i64, sqlx::Error> {
    let new_balance = sqlx::query_scalar::<_, i64>(
        r#"
        INSERT INTO wallets (pan_hash, balance_cents)
        VALUES ($1, $2)
        ON CONFLICT (pan_hash)
        DO UPDATE SET balance_cents = wallets.balance_cents + EXCLUDED.balance_cents,
                      updated_at = now()
        RETURNING balance_cents
        "#,
    )
    .bind(pan_hash)
    .bind(amount_cents)
    .fetch_one(pool)
    .await?;

    Ok(new_balance)
}

// =====================
// DECISIONS por tarjeta (pan_hash)
// =====================

#[derive(Debug, serde::Serialize, FromRow)]
pub struct DecisionRow {
    pub request_id: Uuid,
    pub terminal_id: String,
    pub amount_cents: i64,
    pub response_code: String,
    pub decision: String,
    pub reason: Option<String>,
    pub created_at: DateTime<Utc>,
}

pub async fn get_recent_decisions_by_pan_hash(
    pool: &PgPool,
    pan_hash: &str,
    limit: i64,
) -> Result<Vec<DecisionRow>, sqlx::Error> {
    let rows = sqlx::query_as::<_, DecisionRow>(
        r#"
        SELECT
            request_id,
            terminal_id,
            amount_cents,
            response_code,
            decision,
            reason,
            created_at
        FROM payment_decisions
        WHERE raw_event->>'pan_hash' = $1
        ORDER BY created_at DESC
        LIMIT $2
        "#,
    )
    .bind(pan_hash)
    .bind(limit)
    .fetch_all(pool)
    .await?;

    Ok(rows)
}

// =====================
// TOKENS de transacción (un solo uso)
// =====================

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize, FromRow)]
pub struct TokenConsumeRow {
    pub pan_hash: String,
    pub request_id: Option<Uuid>,
    pub amount_cents: i64,
    pub terminal_id: Option<String>,
    pub created_at: DateTime<Utc>,
    pub expires_at: DateTime<Utc>,
    pub used_at: Option<DateTime<Utc>>,
}

/// Inserta un token (ya hasheado) con TTL (segundos).
/// - token_hash: SHA256(token_plain) (o el hash que definas)
pub async fn insert_tx_token(
    pool: &PgPool,
    token_hash: &str,
    pan_hash: &str,
    request_id: Option<Uuid>,
    amount_cents: i64,
    terminal_id: Option<&str>,
    ttl_seconds: i64,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        r#"
        INSERT INTO transaction_tokens
            (token_hash, pan_hash, request_id, amount_cents, terminal_id, expires_at)
        VALUES
            ($1, $2, $3, $4, $5, now() + ($6 || ' seconds')::interval)
        ON CONFLICT (token_hash) DO NOTHING
        "#,
    )
    .bind(token_hash)
    .bind(pan_hash)
    .bind(request_id)
    .bind(amount_cents)
    .bind(terminal_id)
    .bind(ttl_seconds)
    .execute(pool)
    .await?;

    Ok(())
}

/// Consume el token UNA sola vez (atómico).
/// Devuelve Some(row) si lo consumió; None si:
/// - no existe
/// - está expirado
/// - ya fue usado
pub async fn consume_tx_token_once(
    pool: &PgPool,
    token_hash: &str,
) -> Result<Option<TokenConsumeRow>, sqlx::Error> {
    let row = sqlx::query_as::<_, TokenConsumeRow>(
        r#"
        UPDATE transaction_tokens
        SET used_at = now()
        WHERE token_hash = $1
          AND used_at IS NULL
          AND expires_at > now()
        RETURNING
          pan_hash,
          request_id,
          amount_cents,
          terminal_id,
          created_at,
          expires_at,
          used_at
        "#,
    )
    .bind(token_hash)
    .fetch_optional(pool)
    .await?;

    Ok(row)
}

/// (Opcional) Limpia tokens expirados/usados antiguos
pub async fn cleanup_old_tokens(pool: &PgPool, keep_hours: i64) -> Result<u64, sqlx::Error> {
    let res = sqlx::query(
        r#"
        DELETE FROM transaction_tokens
        WHERE (expires_at < now() - ($1 || ' hours')::interval)
           OR (used_at IS NOT NULL AND used_at < now() - ($1 || ' hours')::interval)
        "#,
    )
    .bind(keep_hours)
    .execute(pool)
    .await?;

    Ok(res.rows_affected())
}

use serde::Serialize;

#[derive(Debug, Serialize)]
pub struct TerminalDecisionRow {
    pub created_at: String,
    pub request_id: String,
    pub stan: String,
    pub terminal_id: String,
    pub amount_cents: i64,
    pub decision: String,
    pub reason: Option<String>,
    pub pan_hash: Option<String>,
}

#[derive(Debug, Serialize)]
pub struct TerminalTodaySummary {
    pub day: String, // "YYYY-MM-DD"
    pub terminal_id: String,
    pub tx_count: i64,
    pub approved_count: i64,
    pub declined_count: i64,
    pub suspect_count: i64,
    pub sum_approved_cents: i64,
    pub unique_cards: i64,
}

pub async fn terminal_today_summary(pool: &PgPool, terminal_id: &str) -> Result<TerminalTodaySummary, sqlx::Error> {
    let row = sqlx::query!(
        r#"
        SELECT
          $1::text as terminal_id,
          now()::date::text as day,
          COUNT(*)::bigint as tx_count,
          SUM(CASE WHEN decision='APPROVED' THEN 1 ELSE 0 END)::bigint as approved_count,
          SUM(CASE WHEN decision='DECLINED' THEN 1 ELSE 0 END)::bigint as declined_count,
          SUM(CASE WHEN decision='SUSPECT'  THEN 1 ELSE 0 END)::bigint as suspect_count,
          COALESCE(SUM(CASE WHEN decision='APPROVED' THEN amount_cents ELSE 0 END),0)::bigint as sum_approved_cents,
          COUNT(DISTINCT raw_event->>'pan_hash')::bigint as unique_cards
        FROM payment_decisions
        WHERE terminal_id = $1
          AND created_at >= date_trunc('day', now())
          AND created_at <  date_trunc('day', now()) + interval '1 day'
        "#,
        terminal_id
    )
    .fetch_one(pool)
    .await?;

    Ok(TerminalTodaySummary {
        terminal_id: row.terminal_id.unwrap_or_else(|| terminal_id.to_string()),
        day: row.day.unwrap_or_else(|| "1970-01-01".to_string()),
        tx_count: row.tx_count.unwrap_or(0),
        approved_count: row.approved_count.unwrap_or(0),
        declined_count: row.declined_count.unwrap_or(0),
        suspect_count: row.suspect_count.unwrap_or(0),
        sum_approved_cents: row.sum_approved_cents.unwrap_or(0),
        unique_cards: row.unique_cards.unwrap_or(0),
    })
}

pub async fn terminal_today_last_decisions(
    pool: &PgPool,
    terminal_id: &str,
    limit: i64,
) -> Result<Vec<TerminalDecisionRow>, sqlx::Error> {
    let rows = sqlx::query!(
        r#"
        SELECT
          created_at::text as created_at,
          request_id::text as request_id,
          stan,
          terminal_id,
          amount_cents,
          decision,
          reason,
          raw_event->>'pan_hash' as pan_hash
        FROM payment_decisions
        WHERE terminal_id = $1
          AND created_at >= date_trunc('day', now())
          AND created_at <  date_trunc('day', now()) + interval '1 day'
        ORDER BY created_at DESC
        LIMIT $2
        "#,
        terminal_id,
        limit
    )
    .fetch_all(pool)
    .await?;

    Ok(rows
        .into_iter()
        .map(|r| TerminalDecisionRow {
            created_at: r.created_at.unwrap_or_default(),
            request_id: r.request_id.unwrap_or_default(),
            stan: r.stan,
            terminal_id: r.terminal_id,
            amount_cents: r.amount_cents,
            decision: r.decision,
            reason: r.reason,
            pan_hash: r.pan_hash,
        })
        .collect())
}

pub async fn get_bus_id_for_terminal(
    pool: &PgPool,
    terminal_id: &str,
) -> Result<Option<String>, sqlx::Error> {
    let row = sqlx::query_scalar::<_, String>(
        r#"SELECT bus_id FROM terminal_registry WHERE terminal_id = $1"#,
    )
    .bind(terminal_id)
    .fetch_optional(pool)
    .await?;

    Ok(row)
}