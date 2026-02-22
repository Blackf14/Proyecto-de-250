use crate::iso8583::message::Iso8583Message;

pub fn validate_required_fields(msg: &Iso8583Message) -> Result<(), String> {
    let required_fields: Vec<u16> = match msg.mti.as_str() {
        "0200" => vec![2, 3, 4, 7, 11, 41],
        "0210" => vec![3, 4, 7, 11, 39, 41],
        _ => return Err(format!("MTI no soportado: {}", msg.mti)),
    };

    for field in required_fields {
        if !msg.fields.contains_key(&field) {
            return Err(format!("Falta el campo obligatorio DE{}", field));
        }
    }
    Ok(())
}
