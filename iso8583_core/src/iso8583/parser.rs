use std::collections::HashMap;

use crate::iso8583::bitmap::hex_bitmap_to_fields;
use crate::iso8583::message::Iso8583Message;
use crate::iso8583::spec::{fixed_field_length, variable_field};

pub fn parse_iso8583(raw: &str) -> Result<Iso8583Message, String> {
    let mut cursor: usize = 0;

    // ----------------------------
    // 1) MTI (4 chars)
    // ----------------------------
    let mti = raw
        .get(cursor..cursor + 4)
        .ok_or("Mensaje demasiado corto para MTI")?
        .to_string();
    cursor += 4;

    // ----------------------------
    // 2) Bitmap primario (16 hex = 64 bits)
    // ----------------------------
    let bitmap1_hex = raw
        .get(cursor..cursor + 16)
        .ok_or("Mensaje demasiado corto para bitmap primario")?;
    cursor += 16;

    let mut active_fields = hex_bitmap_to_fields(bitmap1_hex)?;

    // ----------------------------
    // 3) Bitmap secundario si DE1 está activo
    // ----------------------------
    let has_secondary = active_fields.contains(&1);
    if has_secondary {
        // leer bitmap2
        let bitmap2_hex = raw
            .get(cursor..cursor + 16)
            .ok_or("Mensaje demasiado corto para bitmap secundario")?;
        cursor += 16;

        let mut secondary_fields = hex_bitmap_to_fields(bitmap2_hex)?;

        // bitmap secundario representa DE65..DE128
        for f in secondary_fields.iter_mut() {
            *f += 64;
        }

        // DE1 es control, no dato
        active_fields.retain(|&f| f != 1);

        // Agregamos campos secundarios
        active_fields.extend(secondary_fields);
    }

    // ISO 8583 se procesa en orden ascendente
    active_fields.sort_unstable();

    // ----------------------------
    // 4) Parseo de campos
    // ----------------------------
    let mut fields: HashMap<u16, String> = HashMap::new();

    for field in active_fields {
        // ----------------------------
        // Variable (LLVAR / LLLVAR)
        // ----------------------------
        if let Some((len_digits, max_len)) = variable_field(field) {
            let len_str = raw
                .get(cursor..cursor + len_digits)
                .ok_or(format!("DE{}: no se pudo leer longitud", field))?;

            let data_len: usize = len_str
                .parse()
                .map_err(|_| format!("DE{}: longitud inválida '{}'", field, len_str))?;

            // DEBUG específico para DE2
            if field == 2 {
                println!("DEBUG DE2: len_str='{}' data_len={}", len_str, data_len);
            }

            if data_len > max_len {
                return Err(format!("DE{}: excede longitud máxima", field));
            }

            cursor += len_digits;

            let value = raw
                .get(cursor..cursor + data_len)
                .ok_or(format!("DE{}: datos incompletos", field))?
                .to_string();

            cursor += data_len;
            fields.insert(field, value);
            continue;
        }

        // ----------------------------
        // Fixed-length
        // ----------------------------
        if let Some(fixed_len) = fixed_field_length(field) {
            let value = raw
                .get(cursor..cursor + fixed_len)
                .ok_or(format!("DE{}: datos incompletos", field))?
                .to_string();

            cursor += fixed_len;
            fields.insert(field, value);
            continue;
        }

        // ----------------------------
        // No definido en spec.rs
        // ----------------------------
        return Err(format!(
            "DE{} no soportado aún (defínelo en spec.rs)",
            field
        ));
    }

    // DEBUG (solo para ver si se está corriendo el parseo)
    println!("DEBUG MTI={}", mti);
    println!("DEBUG fields={:?}", fields);
    if cursor < raw.len() {
        println!("DEBUG leftover='{}'", &raw[cursor..]);
    } else {
        println!("DEBUG leftover='' (cursor al final)");
    }

    Ok(Iso8583Message { mti, fields })
}


