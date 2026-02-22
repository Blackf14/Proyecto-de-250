pub fn hex_bitmap_to_fields(hex: &str) -> Result<Vec<u16>, String> {
    if hex.len() != 16 {
        return Err(format!("Bitmap inválido (debe ser 16 HEX): {}", hex.len()));
    }

    let mut fields = Vec::new();

    for (i, ch) in hex.chars().enumerate() {
        let value = ch
            .to_digit(16)
            .ok_or(format!("Carácter HEX inválido en bitmap: {}", ch))?;

        for bit in 0..4 {
            if (value & (1 << (3 - bit))) != 0 {
                let field_number = (i * 4 + bit + 1) as u16;
                fields.push(field_number);
            }
        }
    }

    Ok(fields)
}
