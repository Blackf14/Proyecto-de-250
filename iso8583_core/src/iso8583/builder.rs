use crate::iso8583::message::Iso8583Message;
use std::collections::HashMap;

/// Genera un RRN simple de 12 dígitos a partir de DE7 (MMDDhhmmss) + últimos 2 del STAN.
/// (Para demo; en producción se define con regla del switch)
fn gen_rrn(req: &Iso8583Message) -> Option<String> {
    let de7 = req.fields.get(&7)?; // 10 chars
    let stan = req.fields.get(&11)?; // 6 chars
    let last2 = &stan[stan.len().saturating_sub(2)..];
    Some(format!(
        "{}{}",
        de7,   // 10
        last2  // 2
    ))
}

/// Genera un Auth ID Response de 6 chars (demo)
fn gen_auth_id(req: &Iso8583Message) -> String {
    // demo: usa últimos 6 del STAN, si no, valor fijo
    req.fields
        .get(&11)
        .cloned()
        .unwrap_or_else(|| "ABC123".to_string())
}

pub fn build_0210_response(req: &Iso8583Message) -> Iso8583Message {
    let mut fields = HashMap::new();

    // Copiar campos típicos request→response
    for &de in &[3u16, 4, 7, 11, 41] {
        if let Some(v) = req.fields.get(&de) {
            fields.insert(de, v.clone());
        }
    }

    // Opcionales si existen en el request
    for &de in &[12u16, 13] {
        if let Some(v) = req.fields.get(&de) {
            fields.insert(de, v.clone());
        }
    }

    // Response code aprobado
    fields.insert(39, "00".to_string());

    // RRN (DE37) y Auth ID (DE38)
    if let Some(rrn) = gen_rrn(req) {
        fields.insert(37, rrn);
    }
    fields.insert(38, gen_auth_id(req));

    Iso8583Message {
        mti: "0210".to_string(),
        fields,
    }
}
