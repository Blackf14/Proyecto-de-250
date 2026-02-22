// src/main.rs
mod api;
mod db;
mod events;
mod iso8583;

use api::AppState;
use std::env;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    // ========= Config (ENV con defaults) =========
    // DB dentro de Docker en tu Mac:
    // postgres://admin:admin123@localhost:5432/nfc_payments
    let database_url = env::var("DATABASE_URL")
        .unwrap_or_else(|_| "postgres://admin:admin123@localhost:5432/nfc_payments".to_string());

    // IMPORTANTE: Para que la VM acceda, debe ser 0.0.0.0
    // y luego desde Windows llamas a http://IP_DE_MAC:8080/health
    let bind_addr = env::var("BIND_ADDR").unwrap_or_else(|_| "0.0.0.0:8080".to_string());

    // Salt para pan_hash (ideal: que venga por ENV)
    let pan_salt = env::var("PAN_SALT").unwrap_or_else(|_| "local-dev-salt-change-me".to_string());

    // ========= DB =========
    let pool = db::connect_db(&database_url)
        .await
        .map_err(|e| format!("DB connect failed: {e}"))?;

    let state = AppState { pool, pan_salt };

    // ========= Router =========
    let app = api::router(state);

    // ========= Server =========
    let listener = tokio::net::TcpListener::bind(&bind_addr).await?;
    println!("🚀 API escuchando en http://{}/health", bind_addr);

    axum::serve(listener, app).await?;
    Ok(())
}
