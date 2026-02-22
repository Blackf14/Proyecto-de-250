use anyhow::Result;
use sqlx::PgPool;
use uuid::Uuid;

pub async fn try_debit(
    pool: &PgPool,
    pan_hash: &str,
    request_id: Uuid,
    amount_cents: i64,
) -> Result<bool> {
    // Transacción SERIALIZABLE para evitar doble gasto si llegan dos taps al mismo tiempo
    let mut tx = pool.begin().await?;

    // Bloquea la fila
    let row = sqlx::query!(
        r#"
        SELECT balance_cents
        FROM wallets
        WHERE pan_hash = $1
        FOR UPDATE
        "#,
        pan_hash
    )
    .fetch_optional(&mut *tx)
    .await?;

    let Some(row) = row else {
        tx.rollback().await?;
        return Ok(false); // no wallet
    };

    let balance = row.balance_cents;
    if balance < amount_cents {
        tx.rollback().await?;
        return Ok(false); // fondos insuficientes
    }

    let new_balance = balance - amount_cents;

    sqlx::query!(
        r#"
        UPDATE wallets
        SET balance_cents = $2, updated_at = now()
        WHERE pan_hash = $1
        "#,
        pan_hash,
        new_balance
    )
    .execute(&mut *tx)
    .await?;

    // (opcional) ledger
    sqlx::query!(
        r#"
        INSERT INTO wallet_ledger (pan_hash, request_id, delta_cents, balance_after)
        VALUES ($1, $2, $3, $4)
        "#,
        pan_hash,
        request_id,
        -amount_cents,
        new_balance
    )
    .execute(&mut *tx)
    .await?;

    tx.commit().await?;
    Ok(true)
}