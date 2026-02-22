use std::collections::HashMap;

#[derive(Debug)]
pub struct Iso8583Message {
    pub mti: String,
    pub fields: HashMap<u16, String>,
}
