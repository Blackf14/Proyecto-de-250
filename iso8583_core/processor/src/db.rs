use anyhow::{anyhow, Result};
use serde_json::Value;
use sqlx::PgPool;
use uuid::Uuid;

//
// ==============================
// INSERTAR DECISIÓN
// ==============================
//

pub async fn insert_decision(
    pool: &PgPool,
    request_id: Uuid,
    stan: &str,
    terminal_id: &str,
    bus_id: Option<&str>,
    amount_cents: i64,
    response_code: &str,
    decision: &str,
    reason: Option<&str>,
    raw_event: Value,
) -> Result<()> {
    sqlx::query(
        r#"
        INSERT INTO payment_decisions
        (request_id, stan, terminal_id, bus_id, amount_cents, response_code, decision, reason, raw_event)
        VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)
        ON CONFLICT (request_id) DO NOTHING
        "#
)
.bind(request_id)
.bind(stan)
.bind(terminal_id)
.bind(bus_id)
.bind(amount_cents)
.bind(response_code)
.bind(decision)
.bind(reason)
.bind(raw_event)
.execute(pool)
.await?;

    Ok(())
}

//
// ==============================
// VELOCIDAD POR TERMINAL
// ==============================
//

pub async fn count_recent_by_terminal(pool: &PgPool, terminal_id: &str, seconds: i64) -> Result<i64> {
    let count: i64 = sqlx::query_scalar(
        r#"
        SELECT COUNT(*)
        FROM payment_decisions
        WHERE terminal_id = $1
          AND created_at >= now() - make_interval(secs => $2)
        "#,
    )
    .bind(terminal_id)
    .bind(seconds)
    .fetch_one(pool)
    .await?;

    Ok(count)
}

//
// ==============================
// PERFIL DE TARJETA
// ==============================
//

#[derive(Debug)]
pub struct CardProfile {
    pub fare_cents: i64,
    pub daily_cap_cents: i64,
}

pub async fn get_card_profile(pool: &PgPool, pan_hash: &str) -> Result<Option<CardProfile>> {
    let row = sqlx::query!(
        r#"
        SELECT fare_cents, daily_cap_cents
        FROM card_profiles
        WHERE pan_hash = $1
          AND is_active = true
        "#,
        pan_hash
    )
    .fetch_optional(pool)
    .await?;

    Ok(row.map(|r| CardProfile {
        fare_cents: r.fare_cents,
        daily_cap_cents: r.daily_cap_cents,
    }))
}

//
// ==============================
// SUMA DEL DÍA POR TARJETA
// ==============================
//

pub async fn sum_today_by_pan_hash(pool: &PgPool, pan_hash: &str) -> Result<i64> {
    let sum: i64 = sqlx::query_scalar(
        r#"
        SELECT COALESCE(SUM(amount_cents),0)
        FROM payment_decisions
        WHERE raw_event->>'pan_hash' = $1
          AND created_at::date = now()::date
          AND decision IN ('APPROVED','SUSPECT')
        "#,
    )
    .bind(pan_hash)
    .fetch_one(pool)
    .await?;

    Ok(sum)
}

//
// ==============================
// TAP REPETIDO (ANTI-SPAM)
// ==============================
//

pub async fn count_recent_by_pan_hash(pool: &PgPool, pan_hash: &str, seconds: i64) -> Result<i64> {
    let count: i64 = sqlx::query_scalar(
        r#"
        SELECT COUNT(*)
        FROM payment_decisions
        WHERE raw_event->>'pan_hash' = $1
          AND created_at >= now() - make_interval(secs => $2)
        "#,
    )
    .bind(pan_hash)
    .bind(seconds)
    .fetch_one(pool)
    .await?;

    Ok(count)
}

//
// ==============================
// TOKEN ÚNICO POR TRANSACCIÓN
// (consumir una sola vez)
// ==============================
//

// Lo que retorna si el token es válido y se marcó como usado
#[derive(Debug)]
pub struct TokenConsumeRow {
    pub pan_hash: String,
    pub request_id: Option<Uuid>,
    pub amount_cents: i64,
    pub terminal_id: Option<String>,
}

/// Consume token solo 1 vez:
/// - Si existe, NO expiró y used_at es NULL -> lo marca used_at=now() y retorna datos
/// - Si no -> retorna None
pub async fn consume_tx_token_once(pool: &PgPool, token_hash: &str) -> Result<Option<TokenConsumeRow>> {
    // sqlx::query_as! requiere tipos exactos (y que las columnas existan)
    // Aquí usamos query! y mapeamos manual para evitar peleas.
    let row = sqlx::query!(
        r#"
        UPDATE transaction_tokens
        SET used_at = now()
        WHERE token_hash = $1
          AND used_at IS NULL
          AND expires_at > now()
        RETURNING pan_hash, request_id, amount_cents, terminal_id
        "#,
        token_hash
    )
    .fetch_optional(pool)
    .await
    .map_err(|e| anyhow!("consume_tx_token_once db error: {e}"))?;

    Ok(row.map(|r| TokenConsumeRow {
        pan_hash: r.pan_hash,
        request_id: r.request_id,
        amount_cents: r.amount_cents,
        terminal_id: r.terminal_id,
    }))
}