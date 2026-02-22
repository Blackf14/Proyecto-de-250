// src/api.rs
use axum::{
    extract::{
        ws::{Message, WebSocket, WebSocketUpgrade},
        Path, Query, State,
    },
    http::{header, StatusCode},
    response::{IntoResponse, Response},
    routing::{get, post},
    Json, Router,
};

use rand::{rngs::OsRng, RngCore};
use serde::{Deserialize, Serialize};
use serde_json::json;
use sha2::{Digest, Sha256};
use sqlx::PgPool;
use std::collections::HashMap;
use tokio::time::{interval, Duration};

use crate::db;
use crate::db::get_recent_decisions;
use crate::events::kafka::{publish_payment_event, PaymentEvent};
use crate::iso8583::builder::build_0210_response;
use crate::iso8583::parser::parse_iso8583;
use crate::iso8583::validator::validate_required_fields;

#[derive(Clone)]
pub struct AppState {
    pub pool: PgPool,
    pub pan_salt: String, // lo usamos para hashear PAN y token
}

#[derive(Deserialize)]
pub struct AuthorizeRequest {
    pub raw_msg: String,
}

#[derive(Serialize)]
pub struct AuthorizeResponse {
    pub request_id: String,
    pub response_id: String,
    pub response_mti: String,
    pub response_code: Option<String>,
    pub response_fields: serde_json::Value,

    // ✅ token único por transacción (se devuelve 1 vez)
    pub tx_token: Option<String>,
}

#[derive(Deserialize)]
pub struct TopupRequest {
    pub pan_hash: String,
    pub amount_cents: i64,
}

#[derive(Serialize)]
pub struct WalletView {
    pub pan_hash: String,
    pub balance_cents: i64,
}

pub fn router(state: AppState) -> Router {
    Router::new()
        .route("/health", get(health))
        .route("/iso8583/authorize", post(authorize))
        .route("/decisions", get(list_decisions))
        // wallet & dashboard
        .route("/wallet/:pan_hash", get(get_wallet))
        .route("/wallet/topup", post(topup_wallet))
        .route("/ws/:pan_hash", get(ws_handler))
        .route("/dashboard/:pan_hash", get(dashboard_page))
        .route("/terminal/:terminal_id/today", get(terminal_today))
        .route("/ws_terminal/:terminal_id", get(ws_terminal_handler))
        .route("/terminal_dashboard/:terminal_id", get(terminal_dashboard_page))
        .with_state(state)
}

async fn health() -> impl IntoResponse {
    (StatusCode::OK, "ok")
}

/* =========================
   Helpers: PAN hash
   ========================= */

fn pan_last4(pan: &str) -> Option<String> {
    if pan.len() >= 4 {
        Some(pan[pan.len() - 4..].to_string())
    } else {
        None
    }
}

fn pan_hash(pan: &str, salt: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(salt.as_bytes());
    hasher.update(pan.as_bytes());
    hex::encode(hasher.finalize())
}

/* =========================
   Helpers: One-time token
   ========================= */

// token random (hex)
fn new_token_plain() -> String {
    let mut bytes = [0u8; 32];
    OsRng.fill_bytes(&mut bytes);
    hex::encode(bytes)
}

// hash del token (guardas esto en DB, NO el token en claro)
fn token_hash(token_plain: &str, salt: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(salt.as_bytes());
    hasher.update(token_plain.as_bytes());
    hex::encode(hasher.finalize())
}

/* =========================
   Endpoints
   ========================= */

async fn list_decisions(
    State(state): State<AppState>,
    Query(params): Query<HashMap<String, String>>,
) -> impl IntoResponse {
    let limit = params
        .get("limit")
        .and_then(|v| v.parse::<i64>().ok())
        .unwrap_or(10);

    match get_recent_decisions(&state.pool, limit).await {
        Ok(rows) => (StatusCode::OK, Json(rows)).into_response(),
        Err(e) => (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({ "error": format!("db_error: {e}") })),
        )
            .into_response(),
    }
}

async fn authorize(
    State(state): State<AppState>,
    Json(payload): Json<AuthorizeRequest>,
) -> impl IntoResponse {
    // 1) parse ISO
    let req_msg = match parse_iso8583(&payload.raw_msg) {
        Ok(m) => m,
        Err(e) => {
            return (
                StatusCode::BAD_REQUEST,
                Json(json!({ "error": format!("parse_error: {e}") })),
            )
                .into_response();
        }
    };

    if let Err(e) = validate_required_fields(&req_msg) {
        return (
            StatusCode::UNPROCESSABLE_ENTITY,
            Json(json!({ "error": format!("validation_error: {e}") })),
        )
            .into_response();
    }

    let resp_msg = build_0210_response(&req_msg);

    let stan = req_msg.fields.get(&11).map(|s| s.as_str());
    let terminal = req_msg.fields.get(&41).map(|s| s.as_str());
    let amount_cents = req_msg.fields.get(&4).and_then(|a| a.parse::<i64>().ok());

    let pan_value = req_msg.fields.get(&2).cloned();
    let last4_owned = pan_value.as_deref().and_then(pan_last4);
    let last4 = last4_owned.as_deref();
    let pan_hash_val = pan_value.as_deref().map(|p| pan_hash(p, &state.pan_salt));

    // 2) guardar request
    let req_json = serde_json::to_value(&req_msg.fields).unwrap_or(json!({}));
    let req_id = match db::insert_message(
        &state.pool,
        "request",
        &req_msg.mti,
        stan,
        terminal,
        amount_cents,
        last4,
        pan_hash_val.as_deref(),
        None,
        req_json,
    )
    .await
    {
        Ok(id) => id,
        Err(e) => {
            return (
                StatusCode::INTERNAL_SERVER_ERROR,
                Json(json!({ "error": format!("db_insert_request_error: {e}") })),
            )
                .into_response();
        }
    };

    // 3) guardar response
    let resp_code = resp_msg.fields.get(&39).map(|s| s.as_str());
    let resp_json = serde_json::to_value(&resp_msg.fields).unwrap_or(json!({}));
    let resp_id = match db::insert_message(
        &state.pool,
        "response",
        &resp_msg.mti,
        stan,
        terminal,
        amount_cents,
        last4,
        pan_hash_val.as_deref(),
        resp_code,
        resp_json,
    )
    .await
    {
        Ok(id) => id,
        Err(e) => {
            return (
                StatusCode::INTERNAL_SERVER_ERROR,
                Json(json!({ "error": format!("db_insert_response_error: {e}") })),
            )
                .into_response();
        }
    };

    // 4) generar + guardar token (si hay pan_hash + amount + terminal)
    let mut tx_token_out: Option<String> = None;

    if let (Some(pan_hash_str), Some(amount), Some(term)) =
        (pan_hash_val.as_deref(), amount_cents, terminal)
    {
        let token_plain = new_token_plain();
        let t_hash = token_hash(&token_plain, &state.pan_salt);

        // TTL token (segundos)
        let ttl_seconds: i64 = 60;

        // guardo token_hash en DB (one-time)
        if let Err(e) = db::insert_tx_token(
            &state.pool,
            &t_hash,
            pan_hash_str,
            Some(req_id),
            amount,
            Some(term),
            ttl_seconds,
        )
        .await
        {
            println!("⚠️ insert_tx_token error: {e}");
        } else {
            tx_token_out = Some(token_plain);
        }
    }


        // ✅ bus_id desde registry (opción B)
    let bus_id = match terminal {
        Some(tid) => db::get_bus_id_for_terminal(&state.pool, tid).await.ok().flatten(),
        None => None,
    };

    // 5) publicar evento Kafka (para processor) + incluye tx_token_out
    if let (Some(stan), Some(terminal), Some(amount), Some(resp_code)) =
        (stan, terminal, amount_cents, resp_code)
    {
        let event = PaymentEvent {
            request_id: req_id.to_string(),
            stan: stan.to_string(),
            terminal_id: terminal.to_string(),
            bus_id: bus_id.clone(),
            amount,
            response_code: resp_code.to_string(),
            pan_hash: pan_hash_val.clone(),
            tx_token: tx_token_out.clone(),
        };

        if let Err(e) = publish_payment_event(event).await {
            println!("⚠️ Kafka publish error: {e}");
        }
    }

    // 6) response API (aquí estaba tu error de `out`)
    let out = AuthorizeResponse {
        request_id: req_id.to_string(),
        response_id: resp_id.to_string(),
        response_mti: resp_msg.mti.clone(),
        response_code: resp_msg.fields.get(&39).cloned(),
        response_fields: serde_json::to_value(&resp_msg.fields).unwrap_or(json!({})),
        tx_token: tx_token_out,
    };

    (StatusCode::OK, Json(out)).into_response()
}

/* =========================
   Wallet endpoints
   ========================= */

async fn get_wallet(
    State(state): State<AppState>,
    Path(pan_hash): Path<String>,
) -> impl IntoResponse {
    match db::get_wallet_balance(&state.pool, &pan_hash).await {
        Ok(Some(balance_cents)) => (
            StatusCode::OK,
            Json(WalletView { pan_hash, balance_cents }),
        )
            .into_response(),
        Ok(None) => (
            StatusCode::NOT_FOUND,
            Json(json!({ "error": "wallet_not_found" })),
        )
            .into_response(),
        Err(e) => (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({ "error": format!("db_error: {e}") })),
        )
            .into_response(),
    }
}

async fn topup_wallet(
    State(state): State<AppState>,
    Json(req): Json<TopupRequest>,
) -> impl IntoResponse {
    if req.amount_cents <= 0 {
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({ "error": "amount_cents_must_be_positive" })),
        )
            .into_response();
    }

    match db::topup_wallet(&state.pool, &req.pan_hash, req.amount_cents).await {
        Ok(new_balance) => (
            StatusCode::OK,
            Json(json!({ "pan_hash": req.pan_hash, "new_balance_cents": new_balance })),
        )
            .into_response(),
        Err(e) => (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({ "error": format!("db_error: {e}") })),
        )
            .into_response(),
    }
}

/* =========================
   WebSocket
   ========================= */

async fn ws_handler(
    ws: WebSocketUpgrade,
    State(state): State<AppState>,
    Path(pan_hash): Path<String>,
) -> impl IntoResponse {
    ws.on_upgrade(move |socket| ws_loop(socket, state, pan_hash))
}

async fn ws_loop(mut socket: WebSocket, state: AppState, pan_hash: String) {
    let mut tick = interval(Duration::from_millis(500));
    let mut last_payload: Option<String> = None;

    loop {
        tokio::select! {
            _ = tick.tick() => {
                let balance = db::get_wallet_balance(&state.pool, &pan_hash)
                    .await
                    .ok()
                    .flatten()
                    .unwrap_or(0);

                let last10 = db::get_recent_decisions_by_pan_hash(&state.pool, &pan_hash, 10)
                    .await
                    .unwrap_or_default();

                let payload = json!({
                    "pan_hash": pan_hash,
                    "balance_cents": balance,
                    "recent": last10
                }).to_string();

                if last_payload.as_deref() != Some(&payload) {
                    if socket.send(Message::Text(payload.clone())).await.is_err() {
                        break;
                    }
                    last_payload = Some(payload);
                }
            }

            maybe_msg = socket.recv() => {
                if maybe_msg.is_none() { break; }
            }
        }
    }
}

/* =========================
   Dashboard HTML
   ========================= */

async fn dashboard_page(Path(pan_hash): Path<String>) -> Response {
    let html = format!(
        r#"<!doctype html>
<html>
<head>
  <meta charset="utf-8"/>
  <meta name="viewport" content="width=device-width, initial-scale=1"/>
  <title>NFC Wallet Dashboard</title>
  <style>
    body {{ font-family: Arial, sans-serif; margin: 20px; }}
    .card {{ padding: 16px; border: 1px solid #ddd; border-radius: 12px; max-width: 980px; }}
    .row {{ display:flex; gap: 12px; flex-wrap: wrap; }}
    .kpi {{ padding: 12px; border: 1px solid #eee; border-radius: 10px; min-width: 240px; }}
    table {{ width:100%; border-collapse: collapse; margin-top: 12px; }}
    th, td {{ border-bottom: 1px solid #eee; padding: 8px; text-align:left; font-size: 14px; }}
    .ok {{ color: #0a7; font-weight: 700; }}
    .bad {{ color: #c33; font-weight: 700; }}
    .sus {{ color: #f90; font-weight: 700; }}
    code {{ background: #f6f6f6; padding: 2px 6px; border-radius: 6px; }}
  </style>
</head>
<body>
  <div class="card">
    <h2>Dashboard (tiempo real)</h2>
    <p><b>pan_hash:</b> <code id="ph">{pan_hash}</code></p>

    <div class="row">
      <div class="kpi">
        <div><b>Saldo</b></div>
        <div style="font-size:28px;"><span id="bal">-</span> centavos</div>
        <div style="opacity:.7">($<span id="balusd">-</span>)</div>
      </div>

      <div class="kpi">
        <div><b>Estado WS</b></div>
        <div id="ws" style="font-size:18px;">conectando...</div>
      </div>
    </div>

    <h3>Últimas decisiones</h3>
    <table>
      <thead>
        <tr>
          <th>created_at</th>
          <th>amount</th>
          <th>decision</th>
          <th>reason</th>
          <th>terminal</th>
        </tr>
      </thead>
      <tbody id="rows"></tbody>
    </table>

    <p style="margin-top:12px; opacity:.75">
      Tip: deja corriendo <code>processor</code> para que descuente y el dashboard se actualice.
    </p>
  </div>

<script>
(function() {{
  const panHash = "{pan_hash}";
  const wsUrl = (location.protocol === "https:" ? "wss://" : "ws://") + location.host + "/ws/" + panHash;

  const wsEl = document.getElementById("ws");
  const balEl = document.getElementById("bal");
  const balUsdEl = document.getElementById("balusd");
  const rowsEl = document.getElementById("rows");

  function fmtUsd(cents) {{ return (cents/100).toFixed(2); }}

  function badge(decision) {{
    if (decision === "APPROVED") return '<span class="ok">APPROVED</span>';
    if (decision === "DECLINED") return '<span class="bad">DECLINED</span>';
    return '<span class="sus">SUSPECT</span>';
  }}

  const sock = new WebSocket(wsUrl);
  sock.onopen = () => wsEl.textContent = "conectado ✅";
  sock.onclose = () => wsEl.textContent = "cerrado ❌";
  sock.onerror = () => wsEl.textContent = "error ❌";

  sock.onmessage = (ev) => {{
    const data = JSON.parse(ev.data);

    balEl.textContent = data.balance_cents;
    balUsdEl.textContent = fmtUsd(data.balance_cents);

    rowsEl.innerHTML = "";
    for (const r of data.recent) {{
      const tr = document.createElement("tr");
      tr.innerHTML = `
        <td>${{r.created_at}}</td>
        <td>${{r.amount_cents}}</td>
        <td>${{badge(r.decision)}}</td>
        <td>${{r.reason ?? ""}}</td>
        <td>${{r.terminal_id}}</td>
      `;
      rowsEl.appendChild(tr);
    }}
  }};
}})();
</script>
</body>
</html>"#,
        pan_hash = pan_hash
    );

    (
        StatusCode::OK,
        [(header::CONTENT_TYPE, "text/html; charset=utf-8")],
        html,
    )
        .into_response()
}

async fn terminal_today(
    State(state): State<AppState>,
    Path(terminal_id): Path<String>,
    Query(params): Query<HashMap<String, String>>,
) -> impl IntoResponse {
    let limit = params
        .get("limit")
        .and_then(|v| v.parse::<i64>().ok())
        .unwrap_or(200);

    let summary = match crate::db::terminal_today_summary(&state.pool, &terminal_id).await {
        Ok(x) => x,
        Err(e) => {
            return (
                StatusCode::INTERNAL_SERVER_ERROR,
                Json(json!({ "error": format!("db_error: {e}") })),
            ).into_response();
        }
    };

    let rows = match crate::db::terminal_today_last_decisions(&state.pool, &terminal_id, limit).await {
        Ok(x) => x,
        Err(e) => {
            return (
                StatusCode::INTERNAL_SERVER_ERROR,
                Json(json!({ "error": format!("db_error: {e}") })),
            ).into_response();
        }
    };

    (StatusCode::OK, Json(json!({ "summary": summary, "rows": rows }))).into_response()
}

async fn ws_terminal_handler(
    ws: WebSocketUpgrade,
    State(state): State<AppState>,
    Path(terminal_id): Path<String>,
) -> impl IntoResponse {
    ws.on_upgrade(move |socket| ws_terminal_loop(socket, state, terminal_id))
}

async fn ws_terminal_loop(mut socket: WebSocket, state: AppState, terminal_id: String) {
    let mut tick = interval(Duration::from_millis(700));
    let mut last_payload: Option<String> = None;

    loop {
        tokio::select! {
            _ = tick.tick() => {
                let summary = crate::db::terminal_today_summary(&state.pool, &terminal_id)
                    .await
                    .ok();

                let rows = crate::db::terminal_today_last_decisions(&state.pool, &terminal_id, 200)
                    .await
                    .unwrap_or_default();

                let payload = json!({
                    "terminal_id": terminal_id,
                    "summary": summary,
                    "rows": rows
                }).to_string();

                if last_payload.as_deref() != Some(&payload) {
                    if socket.send(Message::Text(payload.clone())).await.is_err() {
                        break;
                    }
                    last_payload = Some(payload);
                }
            }
            maybe_msg = socket.recv() => {
                if maybe_msg.is_none() { break; }
            }
        }
    }
}

async fn terminal_dashboard_page(Path(terminal_id): Path<String>) -> Response {
    let html = format!(
        r#"<!doctype html>
<html><head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width, initial-scale=1"/>
<title>Terminal Dashboard</title>
<style>
body {{ font-family: Arial, sans-serif; margin: 20px; }}
.card {{ padding:16px; border:1px solid #ddd; border-radius:12px; max-width:1100px; }}
.row {{ display:flex; gap:12px; flex-wrap:wrap; }}
.kpi {{ padding:12px; border:1px solid #eee; border-radius:10px; min-width:220px; }}
table {{ width:100%; border-collapse:collapse; margin-top:12px; }}
th, td {{ border-bottom:1px solid #eee; padding:8px; text-align:left; font-size:14px; }}
.ok {{ color:#0a7; font-weight:700; }}
.bad {{ color:#c33; font-weight:700; }}
.sus {{ color:#f90; font-weight:700; }}
code {{ background:#f6f6f6; padding:2px 6px; border-radius:6px; }}
</style>
</head>
<body>
<div class="card">
  <h2>Terminal Dashboard (tiempo real)</h2>
  <p><b>terminal:</b> <code>{terminal_id}</code></p>

  <div class="row">
    <div class="kpi"><div><b>Tx hoy</b></div><div style="font-size:28px;" id="k_tx">-</div></div>
    <div class="kpi"><div><b>Aprobadas</b></div><div style="font-size:28px;" id="k_ok">-</div></div>
    <div class="kpi"><div><b>Declinadas</b></div><div style="font-size:28px;" id="k_bad">-</div></div>
    <div class="kpi"><div><b>Recaudado</b></div>
      <div style="font-size:28px;"><span id="k_sum">-</span> ctvs</div>
      <div style="opacity:.7">($<span id="k_sumusd">-</span>)</div>
    </div>
    <div class="kpi"><div><b>Tarjetas únicas</b></div><div style="font-size:28px;" id="k_cards">-</div></div>
    <div class="kpi"><div><b>Estado WS</b></div><div style="font-size:18px;" id="ws">conectando...</div></div>
  </div>

  <h3>Transacciones (hoy)</h3>
  <table>
    <thead>
      <tr><th>created_at</th><th>amount</th><th>decision</th><th>reason</th><th>stan</th><th>pan_hash</th></tr>
    </thead>
    <tbody id="rows"></tbody>
  </table>
</div>

<script>
(function() {{
  const terminalId = "{terminal_id}";
  const wsUrl = (location.protocol === "https:" ? "wss://" : "ws://") + location.host + "/ws_terminal/" + terminalId;

  const wsEl = document.getElementById("ws");
  const rowsEl = document.getElementById("rows");
  const kTx = document.getElementById("k_tx");
  const kOk = document.getElementById("k_ok");
  const kBad = document.getElementById("k_bad");
  const kSum = document.getElementById("k_sum");
  const kSumUsd = document.getElementById("k_sumusd");
  const kCards = document.getElementById("k_cards");

  function fmtUsd(cents) {{ return (cents/100).toFixed(2); }}
  function badge(decision) {{
    if (decision === "APPROVED") return '<span class="ok">APPROVED</span>';
    if (decision === "DECLINED") return '<span class="bad">DECLINED</span>';
    return '<span class="sus">SUSPECT</span>';
  }}

  const sock = new WebSocket(wsUrl);
  sock.onopen  = () => wsEl.textContent = "conectado ✅";
  sock.onclose = () => wsEl.textContent = "cerrado ❌";
  sock.onerror = () => wsEl.textContent = "error ❌";

  sock.onmessage = (ev) => {{
    const data = JSON.parse(ev.data);
    const s = data.summary;
    if (s) {{
      kTx.textContent = s.tx_count;
      kOk.textContent = s.approved_count;
      kBad.textContent = s.declined_count;
      kSum.textContent = s.sum_approved_cents;
      kSumUsd.textContent = fmtUsd(s.sum_approved_cents);
      kCards.textContent = s.unique_cards;
    }}
    rowsEl.innerHTML = "";
    for (const r of data.rows) {{
      const tr = document.createElement("tr");
      tr.innerHTML = `
        <td>${{r.created_at}}</td>
        <td>${{r.amount_cents}}</td>
        <td>${{badge(r.decision)}}</td>
        <td>${{r.reason ?? ""}}</td>
        <td>${{r.stan}}</td>
        <td><code>${{r.pan_hash ?? ""}}</code></td>
      `;
      rowsEl.appendChild(tr);
    }}
  }};
}})();
</script>
</body></html>"#
    );

    (
        StatusCode::OK,
        [(header::CONTENT_TYPE, "text/html; charset=utf-8")],
        html,
    ).into_response()
}