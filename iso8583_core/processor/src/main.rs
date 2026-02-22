// processor/src/main.rs
use anyhow::{anyhow, Result};
use dotenvy::dotenv;
use futures_util::StreamExt;
use rdkafka::consumer::{CommitMode, Consumer, StreamConsumer};
use rdkafka::{ClientConfig, Message};
use serde::Deserialize;
use serde_json::Value;
use sha2::{Digest, Sha256};
use sqlx::{postgres::PgPoolOptions, PgPool};
use std::env;
use uuid::Uuid;

mod db;
mod wallet;

#[derive(Debug, Deserialize)]
struct PaymentEvent {
    request_id: String,
    stan: String,
    terminal_id: String,
    bus_id: Option<String>, 
    amount: i64,
    response_code: String,
    pan_hash: Option<String>,

    // 🔐 one-time token (lo manda API por Kafka)
    tx_token: Option<String>,
}

fn get_env(key: &str, default: &str) -> String {
    env::var(key).unwrap_or_else(|_| default.to_string())
}

fn get_env_i64(key: &str, default: i64) -> i64 {
    env::var(key)
        .ok()
        .and_then(|v| v.parse::<i64>().ok())
        .unwrap_or(default)
}

async fn connect_db() -> Result<PgPool> {
    let database_url = get_env(
        "DATABASE_URL",
        "postgres://admin:admin123@localhost:5432/nfc_payments",
    );

    let pool = PgPoolOptions::new()
        .max_connections(5)
        .connect(&database_url)
        .await?;

    println!("🧠 Processor conectado a DB");
    Ok(pool)
}

fn build_consumer(brokers: &str, group_id: &str) -> Result<StreamConsumer> {
    let consumer: StreamConsumer = ClientConfig::new()
        .set("bootstrap.servers", brokers)
        .set("group.id", group_id)
        .set("enable.partition.eof", "false")
        .set("session.timeout.ms", "6000")
        .set("enable.auto.commit", "false") // commit manual
        .set("auto.offset.reset", "earliest")
        .create()
        .map_err(|e| anyhow!("kafka consumer create error: {e}"))?;

    Ok(consumer)
}

fn parse_event(payload_str: &str) -> Result<(PaymentEvent, Value)> {
    let raw_json: Value = serde_json::from_str(payload_str)
        .map_err(|e| anyhow!("invalid json payload: {e} | payload={payload_str}"))?;

    let ev: PaymentEvent = serde_json::from_value(raw_json.clone())
        .map_err(|e| anyhow!("invalid event shape: {e} | json={raw_json}"))?;

    Ok((ev, raw_json))
}

/// ✅ Hash EXACTO como en la API:
/// token_hash = sha256( PAN_SALT + token_plain )
fn token_hash_with_salt(token_plain: &str, salt: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(salt.as_bytes());
    hasher.update(token_plain.as_bytes());
    hex::encode(hasher.finalize())
}

#[tokio::main]
async fn main() -> Result<()> {
    dotenv().ok();

    // Config Kafka
    let brokers = get_env("KAFKA_BROKERS", "localhost:9092");
    let topic = get_env("KAFKA_TOPIC", "iso8583-transactions");
    let group = get_env("KAFKA_GROUP", "iso8583-processor");

    // ✅ DEMO knobs
    let min_repeat_seconds: i64 = get_env_i64("MIN_REPEAT_SECONDS", 0);
    let max_terminal_60s: i64 = get_env_i64("MAX_TERMINAL_60S", 999);

    // ✅ IMPORTANTE: debe ser el MISMO que usa iso8583_core
    let pan_salt = get_env("PAN_SALT", "dev_salt_change_me");

    println!(
        "⚙️ Rules: MIN_REPEAT_SECONDS={} | MAX_TERMINAL_60S={}",
        min_repeat_seconds, max_terminal_60s
    );

    let pool = connect_db().await?;

    let consumer = build_consumer(&brokers, &group)?;
    consumer
        .subscribe(&[&topic])
        .map_err(|e| anyhow!("subscribe error: {e}"))?;

    println!("📥 Kafka brokers={} topic={} group={}", brokers, topic, group);

    let mut stream = consumer.stream();

    while let Some(msg) = stream.next().await {
        match msg {
            Err(e) => {
                println!("❌ Kafka message error: {e}");
                continue;
            }
            Ok(m) => {
                // 1) Payload -> &str
                let payload = match m.payload_view::<str>() {
                    None => {
                        println!("⚠️ Kafka msg sin payload");
                        let _ = consumer.commit_message(&m, CommitMode::Async);
                        continue;
                    }
                    Some(Ok(s)) => s,
                    Some(Err(_)) => {
                        println!("⚠️ Payload no es UTF-8");
                        let _ = consumer.commit_message(&m, CommitMode::Async);
                        continue;
                    }
                };

                // 2) Parse JSON event
                let (ev, raw_event) = match parse_event(payload) {
                    Ok(x) => x,
                    Err(e) => {
                        println!("⚠️ parse_event error: {e}");
                        let _ = consumer.commit_message(&m, CommitMode::Async);
                        continue;
                    }
                };

                // 3) request_id -> UUID
                let request_id = match Uuid::parse_str(&ev.request_id) {
                    Ok(id) => id,
                    Err(_) => {
                        println!("⚠️ request_id inválido: {}", ev.request_id);
                        let _ = consumer.commit_message(&m, CommitMode::Async);
                        continue;
                    }
                };

                // 4) Motor de reglas
                let mut decision = "APPROVED".to_string();
                let mut reason: Option<String> = None;

                // Regla 0: si issuer dijo NO -> DECLINED
                if ev.response_code != "00" {
                    decision = "DECLINED".to_string();
                    reason = Some("issuer_declined".to_string());

                    goto_save(&pool, &consumer, &m, request_id, &ev, &decision, &reason, raw_event)
                        .await?;
                    continue;
                }

                // Necesitamos pan_hash
                let Some(ref pan_hash) = ev.pan_hash else {
                    decision = "DECLINED".to_string();
                    reason = Some("missing_pan_hash".to_string());

                    goto_save(&pool, &consumer, &m, request_id, &ev, &decision, &reason, raw_event)
                        .await?;
                    continue;
                };

                // Perfil
                let profile = db::get_card_profile(&pool, pan_hash).await.unwrap_or(None);
                let Some(profile) = profile else {
                    decision = "DECLINED".to_string();
                    reason = Some("unknown_or_inactive_card".to_string());

                    goto_save(&pool, &consumer, &m, request_id, &ev, &decision, &reason, raw_event)
                        .await?;
                    continue;
                };

                // Tarifa
                if ev.amount != profile.fare_cents {
                    decision = "DECLINED".to_string();
                    reason = Some("invalid_fare".to_string());
                } else {
                    // Cap diario
                    let spent_today = db::sum_today_by_pan_hash(&pool, pan_hash)
                        .await
                        .unwrap_or(0);

                    if spent_today + ev.amount > profile.daily_cap_cents {
                        decision = "DECLINED".to_string();
                        reason = Some("daily_cap_exceeded".to_string());
                    } else {
                        // Anti repeat (solo si min_repeat_seconds > 0)
                        if min_repeat_seconds > 0 {
                            let recent = db::count_recent_by_pan_hash(
                                &pool,
                                pan_hash,
                                min_repeat_seconds,
                            )
                            .await
                            .unwrap_or(0);

                            if recent >= 1 {
                                decision = "SUSPECT".to_string();
                                reason = Some("too_fast_repeat".to_string());
                            }
                        }
                    }
                }

                // Velocity terminal (solo si aún APPROVED y max_terminal_60s > 0)
                if decision == "APPROVED" && max_terminal_60s > 0 {
                    let recent_terminal =
                        db::count_recent_by_terminal(&pool, &ev.terminal_id, 60)
                            .await
                            .unwrap_or(0);

                    if recent_terminal >= max_terminal_60s {
                        decision = "SUSPECT".to_string();
                        reason = Some("velocity_terminal_60s".to_string());
                    }
                }

                // 🔐 TOKEN CHECK: si APPROVED o SUSPECT
                if decision == "APPROVED" || decision == "SUSPECT" {
                    let Some(ref token_plain) = ev.tx_token else {
                        decision = "DECLINED".to_string();
                        reason = Some("missing_tx_token".to_string());

                        goto_save(&pool, &consumer, &m, request_id, &ev, &decision, &reason, raw_event)
                            .await?;
                        continue;
                    };

                    // ✅ hash igual que la API
                    let token_hash = token_hash_with_salt(token_plain, &pan_salt);

                    let consumed = db::consume_tx_token_once(&pool, &token_hash).await;
                    match consumed {
                        Err(e) => {
                            decision = "DECLINED".to_string();
                            reason = Some(format!("token_db_error: {e}"));

                            goto_save(&pool, &consumer, &m, request_id, &ev, &decision, &reason, raw_event)
                                .await?;
                            continue;
                        }
                        Ok(None) => {
                            decision = "DECLINED".to_string();
                            reason = Some("token_invalid_or_used".to_string());

                            goto_save(&pool, &consumer, &m, request_id, &ev, &decision, &reason, raw_event)
                                .await?;
                            continue;
                        }
                        Ok(Some(_row)) => {
                            // ok ✅
                        }
                    }

                    // WALLET: cobrar
                    let ok = wallet::try_debit(&pool, pan_hash, request_id, ev.amount)
                        .await
                        .unwrap_or(false);

                    if !ok {
                        decision = "DECLINED".to_string();
                        reason = Some("insufficient_funds".to_string());
                    }
                }

                // Guardar decisión + commit
                goto_save(&pool, &consumer, &m, request_id, &ev, &decision, &reason, raw_event)
                    .await?;
            }
        }
    }

    Ok(())
}

async fn goto_save(
    pool: &PgPool,
    consumer: &StreamConsumer,
    msg: &rdkafka::message::BorrowedMessage<'_>,
    request_id: Uuid,
    ev: &PaymentEvent,
    decision: &str,
    reason: &Option<String>,
    raw_event: Value,
) -> Result<()> {

    // 🔵 MAPEO TERMINAL → BUS
    let bus_id = match ev.terminal_id.as_str() {
        "601ATM00" | "602ATM00" => Some("BUS-01"),
        _ => None,
    };

    db::insert_decision(
        pool,
        request_id,
        &ev.stan,
        &ev.terminal_id,
        bus_id,
        ev.amount,
        &ev.response_code,
        decision,
        reason.as_deref(),
        raw_event,
    )
    .await?;

    println!(
        "🔎 decision request_id={} stan={} terminal={} amount={} => {} ({:?})",
        ev.request_id, ev.stan, ev.terminal_id, ev.amount, decision, reason
    );

    let _ = consumer.commit_message(msg, CommitMode::Async);
    Ok(())
}