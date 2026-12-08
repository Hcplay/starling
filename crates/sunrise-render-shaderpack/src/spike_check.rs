//! `SUNRISE_SKIN_CHECK=1` (a diagnostic build's, off unless set): the camera's geometry lists
//! searched each frame for the black wedges seen with a pack's shadows on, which cover the sky
//! and follow the camera: a quad with a corner at the eye and another away from it, a corner
//! that is not a number or is past 65536 blocks, or a quad longer than any model's. The first of
//! each kind in each list is logged with its corners, at most every 2 seconds.

use std::sync::Mutex;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use sunrise_render_core::EntityVertex as Vertex;

/// A corner this close to the eye, in blocks...
const EYE: f32 = 0.15;
/// ...with another this far from it makes a wedge out of the quad.
const AWAY: f32 = 2.0;
/// No model's quad is this long, in blocks.
const LONG: f32 = 64.0;

/// Whether `SUNRISE_SKIN_CHECK` is set.
pub fn wanted() -> bool {
    static WANTED: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *WANTED.get_or_init(|| std::env::var_os("SUNRISE_SKIN_CHECK").is_some())
}

/// Milliseconds of the wall clock, for lining these lines up with the game's slow frames.
pub fn stamp() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_millis() % 1_000_000)
}

/// Logs `text` under `kind`, unless that kind was logged in the last 2 seconds.
pub fn note(kind: &str, text: impl FnOnce() -> String) {
    static LAST: Mutex<Vec<(String, Instant)>> = Mutex::new(Vec::new());
    let Ok(mut last) = LAST.lock() else {
        return;
    };
    let now = Instant::now();
    if last
        .iter()
        .any(|(k, t)| k == kind && now.duration_since(*t) < Duration::from_secs(2))
    {
        return;
    }
    last.retain(|(k, _)| k != kind);
    last.push((kind.to_owned(), now));
    log::warn!("SUNRISE_SKIN_CHECK {kind} at {}: {}", stamp(), text());
}

fn length(p: [f32; 3]) -> f32 {
    (p[0] * p[0] + p[1] * p[1] + p[2] * p[2]).sqrt()
}

/// What is wrong with camera-relative `quad`, if anything.
fn fault(quad: &[Vertex]) -> Option<&'static str> {
    if quad
        .iter()
        .any(|v| v.pos.iter().any(|c| !c.is_finite() || c.abs() > 65_536.0))
    {
        return Some("garbage");
    }
    let (near, far) = quad
        .iter()
        .map(|v| length(v.pos))
        .fold((f32::INFINITY, 0.0_f32), |(n, f), d| (n.min(d), f.max(d)));
    if near < EYE && far > AWAY {
        return Some("at the eye");
    }
    let first = quad[0].pos;
    let long = quad
        .iter()
        .map(|v| {
            length([
                v.pos[0] - first[0],
                v.pos[1] - first[1],
                v.pos[2] - first[2],
            ])
        })
        .fold(0.0, f32::max);
    (long > LONG).then_some("long")
}

/// A quad's corners as the log shows them.
pub fn describe(quad: &[Vertex]) -> String {
    quad.iter()
        .map(|v| {
            format!(
                "[{:.3} {:.3} {:.3}] uv [{:.4} {:.4}] layer {:#x} color {:08x} light {:#x} normal {:?}",
                v.pos[0],
                v.pos[1],
                v.pos[2],
                v.uv[0],
                v.uv[1],
                v.layer,
                v.color,
                v.light,
                v.normal
            )
        })
        .collect::<Vec<_>>()
        .join(", ")
}

/// Searches `vertices` (camera-relative quads, the list `label` names) and logs the first quad
/// of each kind of fault, with how many it has. Returns how many quads have one.
pub fn scan(label: &str, vertices: &[Vertex]) -> usize {
    if !vertices.len().is_multiple_of(4) {
        note(&format!("{label} length"), || {
            format!("{} vertices, not whole quads", vertices.len())
        });
    }
    let mut found = 0;
    let mut first: Vec<(&'static str, usize)> = Vec::new();
    for (q, quad) in vertices.chunks_exact(4).enumerate() {
        if let Some(kind) = fault(quad) {
            found += 1;
            if !first.iter().any(|(k, _)| *k == kind) {
                first.push((kind, q));
            }
        }
    }
    for (kind, q) in first {
        note(&format!("{label} {kind}"), || {
            format!(
                "quad {q} of {} ({found} faulty in all): {}",
                vertices.len() / 4,
                describe(&vertices[4 * q..4 * q + 4])
            )
        });
    }
    found
}
