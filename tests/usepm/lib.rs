#[derive(pm::Named)]
pub struct Widget;

#[unsafe(no_mangle)]
pub extern "C" fn spike_name_len() -> usize { Widget::name().len() }
