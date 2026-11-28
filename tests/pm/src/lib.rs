//! A proc macro with no dependencies: rustc on the phone has to dlopen what it just built.
use proc_macro::TokenStream;

#[proc_macro_derive(Named)]
pub fn named(input: TokenStream) -> TokenStream {
    let text = input.to_string();
    let name = text.split_whitespace().skip_while(|w| *w != "struct").nth(1).unwrap_or("X")
        .trim_end_matches(|c: char| !c.is_alphanumeric() && c != '_').to_string();
    format!("impl {name} {{ pub fn name() -> &'static str {{ \"{name}\" }} }}").parse().unwrap()
}
