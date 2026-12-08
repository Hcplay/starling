//! `SUNRISE_SKIN_CHECK=1` (a diagnostic build's, off unless set): each frame's posed entities
//! checked against the model store and the CPU reference ([`super::expand`]), and every
//! [`EVERY`] frames the vertices the shader wrote read back and compared with it. Logs the first
//! problem it finds, with its job, part and span (the entity), at most every 2 seconds, and a
//! summary every 10.

use super::{SkinFrame, SkinJob, SkinVertex};
use crate::mesher::Vertex;
use std::sync::Arc;
use std::sync::atomic::{AtomicU8, Ordering};
use std::time::{Duration, Instant};
use sunrise_render_core::EntitySpan;

const WAITING: u8 = 0;
const MAPPED: u8 = 1;
const FAILED: u8 = 2;
/// Frames between readbacks.
const EVERY: u64 = 30;
/// A posed coordinate farther than this from the camera, in blocks, is garbage.
const FAR: f32 = 65_536.0;
/// A posed quad wider than this, in blocks, is no entity model's.
const WIDE: f32 = 48.0;
const SIZE: u64 = std::mem::size_of::<Vertex>() as u64;

/// Whether `SUNRISE_SKIN_CHECK` is set.
pub(crate) fn wanted() -> bool {
    static WANTED: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *WANTED.get_or_init(|| std::env::var_os("SUNRISE_SKIN_CHECK").is_some())
}

pub(crate) struct SkinCheck {
    frame: u64,
    started: Instant,
    summary: Instant,
    /// When each kind of problem was last logged.
    last_log: std::collections::HashMap<&'static str, Instant>,
    stats: Stats,
    pending: Option<Readback>,
}

#[derive(Default)]
struct Stats {
    frames: u64,
    jobs: u64,
    vertices: u64,
    problems: u64,
    readbacks: u64,
    differing: u64,
}

struct Readback {
    buffer: wgpu::Buffer,
    expected: Vec<Vertex>,
    jobs: Vec<SkinJob>,
    spans: Vec<EntitySpan>,
    frame: u64,
    state: Arc<AtomicU8>,
    /// The frame the map was asked for, once it was.
    requested: Option<u64>,
}

impl SkinCheck {
    pub(crate) fn new() -> Self {
        log::warn!(
            "SUNRISE_SKIN_CHECK: posed entities checked each frame, read back every {EVERY}"
        );
        let now = Instant::now();
        Self {
            frame: 0,
            started: now,
            summary: now,
            last_log: Default::default(),
            stats: Stats::default(),
            pending: None,
        }
    }

    /// One frame's check, after its jobs were recorded into `encoder`, writing `out` from vertex
    /// 0 (a shader pack's entity buffer). `queue` is reached only after the last frame was
    /// submitted (`submit::Queue`'s deref waits for it): its readback can be mapped.
    pub(crate) fn frame(
        &mut self,
        device: &wgpu::Device,
        _queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        model: &[SkinVertex],
        frame: &SkinFrame,
        out: &wgpu::Buffer,
    ) {
        self.frame += 1;
        self.collect();
        self.stats.frames += 1;
        self.stats.jobs += frame.jobs.len() as u64;
        self.stats.vertices += u64::from(frame.vertices);
        let at = self.frame;
        if let Some(problem) = spans(frame) {
            self.problem("spans", || format!("frame {at}: {problem}"));
        }
        let expected = match structure(model, frame) {
            Err(problem) => {
                self.problem("jobs", || format!("frame {at}: {problem}"));
                None
            }
            Ok(()) => Some(super::expand(model, frame)),
        };
        if let Some(expected) = &expected
            && let Some(problem) = geometry(model, frame, expected)
        {
            self.problem("geometry", || format!("frame {at}: {problem}"));
        }
        if self.pending.is_none()
            && self.frame.is_multiple_of(EVERY)
            && frame.vertices > 0
            && let Some(expected) = expected
        {
            let bytes = u64::from(frame.vertices) * SIZE;
            if bytes <= out.size() {
                let buffer = device.create_buffer(&wgpu::BufferDescriptor {
                    label: Some("Entity skinning check"),
                    size: bytes,
                    usage: wgpu::BufferUsages::MAP_READ | wgpu::BufferUsages::COPY_DST,
                    mapped_at_creation: false,
                });
                encoder.copy_buffer_to_buffer(out, 0, &buffer, 0, bytes);
                self.pending = Some(Readback {
                    buffer,
                    expected,
                    jobs: frame.jobs.clone(),
                    spans: frame.spans.clone(),
                    frame: at,
                    state: Arc::new(AtomicU8::new(WAITING)),
                    requested: None,
                });
            } else {
                let size = out.size();
                self.problem("target", || {
                    format!(
                        "frame {at}: {} posed vertices past the {size}-byte target",
                        frame.vertices
                    )
                });
            }
        }
        if self.summary.elapsed() >= Duration::from_secs(10) {
            self.summary = Instant::now();
            let s = &self.stats;
            log::warn!(
                "SUNRISE_SKIN_CHECK: {:.0} s, {} frames, {} jobs, {} vertices, {} problems, {} readbacks, {} differing",
                self.started.elapsed().as_secs_f32(),
                s.frames,
                s.jobs,
                s.vertices,
                s.problems,
                s.readbacks,
                s.differing
            );
        }
    }

    /// Counts a problem, and logs it unless one of its kind was logged in the last 2 seconds.
    fn problem(&mut self, kind: &'static str, text: impl FnOnce() -> String) {
        self.stats.problems += 1;
        let now = Instant::now();
        if self
            .last_log
            .get(kind)
            .is_some_and(|t| now.duration_since(*t) < Duration::from_secs(2))
        {
            return;
        }
        self.last_log.insert(kind, now);
        log::warn!(
            "SUNRISE_SKIN_CHECK {kind} problem #{}: {}",
            self.stats.problems,
            text()
        );
    }

    /// Maps the readback once its frame was submitted, and compares it once mapped.
    fn collect(&mut self) {
        let Some(pending) = &mut self.pending else {
            return;
        };
        let Some(requested) = pending.requested else {
            pending.requested = Some(self.frame);
            let state = pending.state.clone();
            pending
                .buffer
                .slice(..)
                .map_async(wgpu::MapMode::Read, move |result| {
                    state.store(
                        if result.is_ok() { MAPPED } else { FAILED },
                        Ordering::Release,
                    );
                });
            return;
        };
        match pending.state.load(Ordering::Acquire) {
            WAITING if self.frame - requested < 600 => return,
            WAITING => {
                let from = pending.frame;
                self.pending = None;
                self.problem("readback", || {
                    format!("readback of frame {from} never mapped")
                });
                return;
            }
            FAILED => {
                self.pending = None;
                return;
            }
            _ => {}
        }
        let Some(pending) = self.pending.take() else {
            return;
        };
        self.stats.readbacks += 1;
        let report = match pending.buffer.slice(..).get_mapped_range() {
            Ok(range) => compare(&range, &pending),
            Err(_) => None,
        };
        pending.buffer.unmap();
        if let Some((differing, text)) = report {
            self.stats.differing += differing;
            self.problem("readback", || text);
        }
    }
}

/// The jobs' and spans' bookkeeping: what the shader and the pack's draws rely on.
fn structure(model: &[SkinVertex], frame: &SkinFrame) -> Result<(), String> {
    for (jobs, total, what) in [
        (&frame.jobs, frame.vertices, "job"),
        (&frame.outline_jobs, frame.outline_vertices, "outline job"),
    ] {
        let mut running = 0u32;
        for (k, job) in jobs.iter().enumerate() {
            if job.dst != running {
                return Err(format!(
                    "{what} {k} writes from {} but the jobs before end at {running}: {job:?}",
                    job.dst
                ));
            }
            if !job.count.is_multiple_of(4) || job.mode > SkinJob::FLAT {
                return Err(format!("{what} {k} is no whole quads or no mode: {job:?}"));
            }
            let end = job.first as usize + job.count as usize;
            if end > model.len() {
                return Err(format!(
                    "{what} {k} reads model vertices to {end} of {}: {job:?}",
                    model.len()
                ));
            }
            for (i, v) in model[job.first as usize..end].iter().enumerate() {
                let part = job.part as usize + v.part as usize;
                if part >= frame.parts.len() || v.axis >= 6 {
                    return Err(format!(
                        "{what} {k} vertex {i} takes part {part} of {} (axis {}): {job:?} {v:?}",
                        frame.parts.len(),
                        v.axis
                    ));
                }
            }
            running += job.count;
        }
        if running != total {
            return Err(format!(
                "{what}s write {running} vertices, the frame counts {total}"
            ));
        }
    }
    Ok(())
}

/// The spans' order (`skin_runs` walks them with the jobs): the first that is out of place.
fn spans(frame: &SkinFrame) -> Option<String> {
    let mut last = 0;
    for (i, span) in frame.spans.iter().enumerate() {
        if span.start < last || !span.start.is_multiple_of(4) || span.start > frame.vertices {
            return Some(format!(
                "span {i} of {} starts at {} after {last}, of {} vertices: {span:?}",
                frame.spans.len(),
                span.start,
                frame.vertices
            ));
        }
        last = span.start;
    }
    if frame.vertices > 0 && frame.spans.first().is_none_or(|s| s.start != 0) {
        return Some(format!(
            "{} posed vertices, the first span {:?}",
            frame.vertices,
            frame.spans.first()
        ));
    }
    None
}

/// The first posed position that is garbage, or quad too wide for an entity model.
fn geometry(model: &[SkinVertex], frame: &SkinFrame, expected: &[Vertex]) -> Option<String> {
    for (q, quad) in expected.chunks(4).enumerate() {
        let i = q * 4;
        let bad = quad
            .iter()
            .position(|v| v.pos.iter().any(|c| !c.is_finite() || c.abs() > FAR));
        let wide = quad
            .iter()
            .map(|v| distance(v.pos, quad[0].pos))
            .fold(0.0, f32::max);
        if bad.is_none() && wide <= WIDE {
            continue;
        }
        let at = i + bad.unwrap_or(0);
        let what = match bad {
            Some(_) => format!("vertex {at} at {:?}", expected[at].pos),
            None => format!(
                "quad at vertex {i} {wide:.1} blocks wide: {:?}",
                quad_pos(quad)
            ),
        };
        return Some(format!(
            "{what}; {}",
            whose(model, frame, &frame.jobs, &frame.spans, at)
        ));
    }
    None
}

/// The job, model vertex, part and span vertex `at` comes from.
fn whose(
    model: &[SkinVertex],
    frame: &SkinFrame,
    jobs: &[SkinJob],
    spans: &[EntitySpan],
    at: usize,
) -> String {
    let at = at as u32;
    let span = spans.iter().rev().find(|s| s.start <= at);
    let Some((k, job)) = jobs
        .iter()
        .enumerate()
        .find(|(_, j)| j.dst <= at && at < j.dst + j.count)
    else {
        return format!("no job; span {span:?}");
    };
    let v = model.get((job.first + at - job.dst) as usize);
    let part = v.and_then(|v| frame.parts.get(job.part as usize + v.part as usize));
    format!(
        "job {k} of {} {job:?}; model vertex {v:?}; part {:?}; span {span:?}",
        jobs.len(),
        part.map(|p| p.matrix)
    )
}

/// What the shader wrote against the reference: the count that differ, and the first.
fn compare(data: &[u8], pending: &Readback) -> Option<(u64, String)> {
    let mut differing = 0u64;
    let mut far = 0u64;
    let mut first = None;
    let mut zero = true;
    for (i, (bytes, want)) in data
        .chunks_exact(SIZE as usize)
        .zip(&pending.expected)
        .enumerate()
    {
        zero &= bytes.iter().all(|b| *b == 0);
        let got: Vertex = bytemuck::pod_read_unaligned(bytes);
        if got.pos.iter().any(|c| !c.is_finite() || c.abs() > FAR) {
            far += 1;
        }
        if !same(&got, want) {
            differing += 1;
            if first.is_none() {
                first = Some((i, got));
            }
        }
    }
    if zero {
        return Some((
            0,
            format!(
                "readback of frame {} is all zero (not submitted?)",
                pending.frame
            ),
        ));
    }
    let (i, got) = first?;
    let job = pending
        .jobs
        .iter()
        .enumerate()
        .find(|(_, j)| j.dst as usize <= i && i < (j.dst + j.count) as usize);
    let span = pending.spans.iter().rev().find(|s| s.start as usize <= i);
    Some((
        differing,
        format!(
            "readback of frame {}: {differing} of {} posed vertices differ ({far} garbage); first {i}: got {got:?} want {:?}; job {job:?}; span {span:?}",
            pending.frame,
            pending.expected.len(),
            pending.expected[i]
        ),
    ))
}

/// The shader's vertex against the reference's, with room for the GPU's rounding.
fn same(got: &Vertex, want: &Vertex) -> bool {
    let near = |a: f32, b: f32, room: f32| a == b || (a - b).abs() <= room * (1.0 + b.abs());
    got.pos.iter().zip(want.pos).all(|(a, b)| near(*a, b, 1e-4))
        && got.uv.iter().zip(want.uv).all(|(a, b)| near(*a, b, 1e-4))
        && got
            .glint_uv
            .iter()
            .zip(want.glint_uv)
            .all(|(a, b)| near(*a, b, 1e-4))
        && got.layer == want.layer
        && got.color == want.color
        && got.light == want.light
        && got
            .normal
            .iter()
            .zip(want.normal)
            .all(|(a, b)| (i16::from(*a) - i16::from(b)).abs() <= 1)
}

fn distance(a: [f32; 3], b: [f32; 3]) -> f32 {
    glam::Vec3::from_array(a).distance(glam::Vec3::from_array(b))
}

fn quad_pos(quad: &[Vertex]) -> Vec<[f32; 3]> {
    quad.iter().map(|v| v.pos).collect()
}
