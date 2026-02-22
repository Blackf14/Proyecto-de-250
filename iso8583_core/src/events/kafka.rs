use anyhow::{anyhow, Result};
use rdkafka::producer::{FutureProducer, FutureRecord};
use rdkafka::ClientConfig;
use serde::{Deserialize, Serialize};
use std::time::Duration;

#[derive(Debug, Serialize, Deserialize)]
pub struct PaymentEvent {
    pub request_id: String,
    pub stan: String,
    pub terminal_id: String,
    pub bus_id: Option<String>, 
    pub amount: i64,
    pub response_code: String,
    pub pan_hash: Option<String>,
    pub tx_token: Option<String>,
}

pub async fn publish_payment_event(ev: PaymentEvent) -> Result<()> {
    let brokers =
        std::env::var("KAFKA_BROKERS").unwrap_or_else(|_| "localhost:9092".to_string());
    let topic =
        std::env::var("KAFKA_TOPIC").unwrap_or_else(|_| "iso8583-transactions".to_string());

    let producer: FutureProducer = ClientConfig::new()
        .set("bootstrap.servers", &brokers)
        .create()
        .map_err(|e| anyhow!("producer create error: {e}"))?;

    let payload = serde_json::to_string(&ev).map_err(|e| anyhow!("json serialize error: {e}"))?;

    let record = FutureRecord::to(&topic)
        .key(&ev.request_id)
        .payload(&payload);

    // 👇 así Rust ya no se queja de inferencia
    match producer.send(record, Duration::from_secs(3)).await {
        Ok(_delivery) => Ok(()),
        Err((e, _msg)) => Err(anyhow!("kafka send error: {e}")),
    }
}