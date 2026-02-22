use std::collections::HashMap;

/// Retorna la longitud fija de un DE (si es fixed).
pub fn fixed_field_length(field: u16) -> Option<usize> {
    match field {
        3 => Some(6),   // Processing Code
        4 => Some(12),  // Amount
        7 => Some(10),  // Transmission Date & Time
        11 => Some(6),  // STAN
        12 => Some(6),  // Local Time
        13 => Some(4),  // Local Date
        28 => Some(9),  // Fee (demo)
        33 => Some(11), // Forwarding Institution (demo)
        41 => Some(8),  // Terminal ID
        _ => None,
    }
}

/// Para campos variables: (digits_de_longitud, longitud_max)
/// LLVAR = 2 dígitos, LLLVAR = 3 dígitos.
pub fn variable_field(field: u16) -> Option<(usize, usize)> {
    match field {
        2 => Some((2, 19)), // DE2 PAN: LLVAR hasta 19
        // 35 => Some((2, 37)), // DE35 Track2 (cuando lo uses)
        _ => None,
    }
}

/// (Opcional) Si luego quieres un mapa completo fixed (no lo usa el parser actual)
#[allow(dead_code)]
pub fn fixed_field_lengths() -> HashMap<u16, usize> {
    let mut map = HashMap::new();
    for f in [3u16, 4, 7, 11, 12, 13, 28, 33, 41] {
        if let Some(len) = fixed_field_length(f) {
            map.insert(f, len);
        }
    }
    map
}

