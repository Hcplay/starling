//! A small dylib: a few std types, a trait object and a C export.
use std::collections::HashMap;

pub trait Shape { fn area(&self) -> f64; }
pub struct Square(pub f64);
impl Shape for Square { fn area(&self) -> f64 { self.0 * self.0 } }

#[unsafe(no_mangle)]
pub extern "C" fn spike_hello(n: u32) -> u64 {
    let mut m: HashMap<u32, String> = HashMap::new();
    for i in 0..n { m.insert(i, format!("item {i}")); }
    let shapes: Vec<Box<dyn Shape>> = (0..n).map(|i| Box::new(Square(i as f64)) as Box<dyn Shape>).collect();
    m.values().map(|s| s.len() as u64).sum::<u64>() + shapes.iter().map(|s| s.area() as u64).sum::<u64>()
}
