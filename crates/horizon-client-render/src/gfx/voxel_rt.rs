//! Software 3D Voxel Ray-Tracing world volume (128x64x128 toroidal `Rgba8Unorm` `Texture3D`)
//! for GPUs without hardware `VK_KHR_ray_query` (such as Arm Mali-G615 MC2).
//!
//! Each voxel stores `[R, G, B, A]` where:
//! - `A == 0`: air (empty)
//! - `1..=200`: solid opaque block
//! - `201..=250`: emissive block (torches, lava, glowstone, sea lanterns)
//! - `251..=255`: water / translucent block

use std::collections::{HashMap, HashSet};

use super::SectionKey;
use crate::mesher::TerrainVertex;

pub const VOXEL_W: i32 = 128;
pub const VOXEL_H: i32 = 64;
pub const VOXEL_D: i32 = 128;
const SECTION: i32 = 16;
const SECTION_VOXELS: usize = (SECTION * SECTION * SECTION) as usize;
const DROP_DISTANCE_SQ: f64 = 112.0 * 112.0;

/// Computes the average RGB color for each sprite layer in the terrain atlas.
pub fn compute_sprite_colors(sprite_pixels: &[u8], sprite_size: u32, layers: u32) -> Vec<[u8; 3]> {
    let texels_per_layer = (sprite_size * sprite_size) as usize;
    let bytes_per_layer = texels_per_layer * 4;
    let mut out = Vec::with_capacity(layers as usize);
    for layer in 0..layers as usize {
        let start = layer * bytes_per_layer;
        if start + bytes_per_layer > sprite_pixels.len() {
            out.push([180, 180, 180]);
            continue;
        }
        let slice = &sprite_pixels[start..start + bytes_per_layer];
        let (mut r_sum, mut g_sum, mut b_sum, mut count) = (0u64, 0u64, 0u64, 0u64);
        for px in slice.chunks_exact(4) {
            if px[3] >= 32 {
                r_sum += u64::from(px[0]);
                g_sum += u64::from(px[1]);
                b_sum += u64::from(px[2]);
                count += 1;
            }
        }
        if count == 0 {
            out.push([180, 180, 180]);
        } else {
            out.push([
                (r_sum / count) as u8,
                (g_sum / count) as u8,
                (b_sum / count) as u8,
            ]);
        }
    }
    out
}

#[inline]
fn voxel_idx(lx: usize, ly: usize, lz: usize) -> usize {
    (ly * 16 + lz) * 16 + lx
}

#[inline]
fn pack_rgba(r: u8, g: u8, b: u8, a: u8) -> u32 {
    u32::from_le_bytes([r, g, b, a])
}

#[inline]
fn unpack_tint(color: u32) -> [u8; 3] {
    let bytes = color.to_le_bytes();
    [bytes[0], bytes[1], bytes[2]]
}

#[inline]
fn mul_rgb(a: [u8; 3], b: [u8; 3]) -> [u8; 3] {
    [
        ((u16::from(a[0]) * u16::from(b[0])) / 255) as u8,
        ((u16::from(a[1]) * u16::from(b[1])) / 255) as u8,
        ((u16::from(a[2]) * u16::from(b[2])) / 255) as u8,
    ]
}

/// Toroidal 3D voxel grid + per-section CPU cache for fast incremental GPU uploads.
#[derive(Default)]
pub struct VoxelRtWorld {
    sprite_colors: Vec<[u8; 3]>,
    sections: HashMap<SectionKey, Vec<u32>>,
    dirty: HashSet<SectionKey>,
    texture: Option<wgpu::Texture>,
    view: Option<wgpu::TextureView>,
    last_center: Option<[i32; 3]>,
    needs_full_sync: bool,
}

impl VoxelRtWorld {
    pub fn set_sprite_colors(&mut self, colors: Vec<[u8; 3]>) {
        self.sprite_colors = colors;
    }

    pub fn ensure_view(&mut self, device: &wgpu::Device) -> &wgpu::TextureView {
        if self.texture.is_none() {
            let tex = device.create_texture(&wgpu::TextureDescriptor {
                label: Some("Voxel RT 3D grid"),
                size: wgpu::Extent3d {
                    width: VOXEL_W as u32,
                    height: VOXEL_H as u32,
                    depth_or_array_layers: VOXEL_D as u32,
                },
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D3,
                format: wgpu::TextureFormat::Rgba8Unorm,
                usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
                view_formats: &[],
            });
            self.view = Some(tex.create_view(&wgpu::TextureViewDescriptor::default()));
            self.texture = Some(tex);
            self.needs_full_sync = true;
        }
        self.view.as_ref().expect("voxel rt view initialized")
    }

    pub fn note_upload(
        &mut self,
        key: SectionKey,
        solid: &[TerrainVertex],
        translucent: &[TerrainVertex],
        lights: &[([i32; 3], u32)],
    ) {
        if solid.is_empty() && translucent.is_empty() && lights.is_empty() {
            self.forget(key);
            return;
        }
        let mut grid = vec![0u32; SECTION_VOXELS];
        for quad in solid.chunks_exact(4) {
            let cx = ((quad[0].pos[0] + quad[2].pos[0]) * 0.5).floor() as i32;
            let cy = ((quad[0].pos[1] + quad[2].pos[1]) * 0.5).floor() as i32;
            let cz = ((quad[0].pos[2] + quad[2].pos[2]) * 0.5).floor() as i32;
            if !(0..SECTION).contains(&cx)
                || !(0..SECTION).contains(&cy)
                || !(0..SECTION).contains(&cz)
            {
                continue;
            }
            let base = self
                .sprite_colors
                .get(quad[0].layer as usize)
                .copied()
                .unwrap_or([180, 180, 180]);
            let tint = unpack_tint(quad[0].color);
            let rgb = mul_rgb(base, tint);
            let block_light = (quad[0].light >> 8) as u8;
            let alpha = if block_light >= 192 { 230 } else { 160 };
            grid[voxel_idx(cx as usize, cy as usize, cz as usize)] =
                pack_rgba(rgb[0], rgb[1], rgb[2], alpha);
        }
        for quad in translucent.chunks_exact(4) {
            let cx = ((quad[0].pos[0] + quad[2].pos[0]) * 0.5).floor() as i32;
            let cy = ((quad[0].pos[1] + quad[2].pos[1]) * 0.5).floor() as i32;
            let cz = ((quad[0].pos[2] + quad[2].pos[2]) * 0.5).floor() as i32;
            if !(0..SECTION).contains(&cx)
                || !(0..SECTION).contains(&cy)
                || !(0..SECTION).contains(&cz)
            {
                continue;
            }
            let idx = voxel_idx(cx as usize, cy as usize, cz as usize);
            if grid[idx] == 0 {
                let base = self
                    .sprite_colors
                    .get(quad[0].layer as usize)
                    .copied()
                    .unwrap_or([64, 128, 220]);
                let tint = unpack_tint(quad[0].color);
                let rgb = mul_rgb(base, tint);
                grid[idx] = pack_rgba(rgb[0], rgb[1], rgb[2], 255);
            }
        }
        let ox = key.0 * SECTION;
        let oy = key.1 * SECTION;
        let oz = key.2 * SECTION;
        for (pos, _) in lights {
            let lx = pos[0] - ox;
            let ly = pos[1] - oy;
            let lz = pos[2] - oz;
            if (0..SECTION).contains(&lx) && (0..SECTION).contains(&ly) && (0..SECTION).contains(&lz)
            {
                let idx = voxel_idx(lx as usize, ly as usize, lz as usize);
                let cur = grid[idx].to_le_bytes();
                let (r, g, b) = if cur[3] == 0 {
                    (255, 200, 110)
                } else {
                    (cur[0].max(160), cur[1].max(130), cur[2].max(70))
                };
                grid[idx] = pack_rgba(r, g, b, 230);
            }
        }
        self.sections.insert(key, grid);
        self.dirty.insert(key);
    }

    pub fn forget(&mut self, key: SectionKey) {
        if self.sections.remove(&key).is_some() {
            self.dirty.insert(key);
        }
    }

    pub fn forget_column(&mut self, x: i32, z: i32) {
        let dead: Vec<SectionKey> = self
            .sections
            .keys()
            .filter(|k| k.0 == x && k.2 == z)
            .copied()
            .collect();
        for k in dead {
            self.forget(k);
        }
    }

    pub fn clear(&mut self) {
        self.sections.clear();
        self.dirty.clear();
        self.last_center = None;
        self.needs_full_sync = true;
    }

    pub fn sync(&mut self, device: &wgpu::Device, queue: &wgpu::Queue, camera: glam::DVec3) {
        self.ensure_view(device);
        let dead: Vec<SectionKey> = self
            .sections
            .keys()
            .filter(|k| {
                let dx = (k.0 * SECTION + 8) as f64 - camera.x;
                let dy = (k.1 * SECTION + 8) as f64 - camera.y;
                let dz = (k.2 * SECTION + 8) as f64 - camera.z;
                dx * dx + dy * dy + dz * dz > DROP_DISTANCE_SQ
            })
            .copied()
            .collect();
        for k in dead {
            self.sections.remove(&k);
        }

        let center = [
            camera.x.floor() as i32,
            camera.y.floor() as i32,
            camera.z.floor() as i32,
        ];
        let Some(tex) = self.texture.as_ref() else {
            return;
        };

        let moved_far = self.last_center.is_none_or(|prev| {
            (center[0] - prev[0]).abs() >= 16
                || (center[1] - prev[1]).abs() >= 16
                || (center[2] - prev[2]).abs() >= 16
        });

        if self.needs_full_sync || moved_far {
            let mut volume = vec![0u32; (VOXEL_W * VOXEL_H * VOXEL_D) as usize];
            let min_w = [center[0] - 63, center[1] - 31, center[2] - 63];
            let max_w = [center[0] + 63, center[1] + 31, center[2] + 63];
            for (&key, grid) in &self.sections {
                let sx0 = key.0 * SECTION;
                let sy0 = key.1 * SECTION;
                let sz0 = key.2 * SECTION;
                let x0 = sx0.max(min_w[0]);
                let x1 = (sx0 + SECTION - 1).min(max_w[0]);
                let y0 = sy0.max(min_w[1]);
                let y1 = (sy0 + SECTION - 1).min(max_w[1]);
                let z0 = sz0.max(min_w[2]);
                let z1 = (sz0 + SECTION - 1).min(max_w[2]);
                if x0 > x1 || y0 > y1 || z0 > z1 {
                    continue;
                }
                for wy in y0..=y1 {
                    let ty = (wy & (VOXEL_H - 1)) as usize;
                    let ly = (wy - sy0) as usize;
                    for wz in z0..=z1 {
                        let tz = (wz & (VOXEL_D - 1)) as usize;
                        let lz = (wz - sz0) as usize;
                        for wx in x0..=x1 {
                            let tx = (wx & (VOXEL_W - 1)) as usize;
                            let lx = (wx - sx0) as usize;
                            let v = grid[voxel_idx(lx, ly, lz)];
                            if v != 0 {
                                volume[(tz * VOXEL_H as usize + ty) * VOXEL_W as usize + tx] = v;
                            }
                        }
                    }
                }
            }
            queue.write_texture(
                wgpu::TexelCopyTextureInfo {
                    texture: tex,
                    mip_level: 0,
                    origin: wgpu::Origin3d::ZERO,
                    aspect: wgpu::TextureAspect::All,
                },
                bytemuck::cast_slice(&volume),
                wgpu::TexelCopyBufferLayout {
                    offset: 0,
                    bytes_per_row: Some(VOXEL_W as u32 * 4),
                    rows_per_image: Some(VOXEL_H as u32),
                },
                wgpu::Extent3d {
                    width: VOXEL_W as u32,
                    height: VOXEL_H as u32,
                    depth_or_array_layers: VOXEL_D as u32,
                },
            );
            self.dirty.clear();
            self.last_center = Some(center);
            self.needs_full_sync = false;
            return;
        }

        // Incremental update: upload newly exposed boundary slabs when camera moves, plus dirty sections.
        if let Some(prev) = self.last_center {
            if center[0] != prev[0] {
                let (x0, x1) = if center[0] > prev[0] {
                    (prev[0] + 64, center[0] + 63)
                } else {
                    (center[0] - 63, prev[0] - 64)
                };
                upload_world_box(
                    queue,
                    tex,
                    &self.sections,
                    [x0, center[1] - 31, center[2] - 63],
                    [x1, center[1] + 31, center[2] + 63],
                );
            }
            if center[1] != prev[1] {
                let (y0, y1) = if center[1] > prev[1] {
                    (prev[1] + 32, center[1] + 31)
                } else {
                    (center[1] - 31, prev[1] - 32)
                };
                upload_world_box(
                    queue,
                    tex,
                    &self.sections,
                    [center[0] - 63, y0, center[2] - 63],
                    [center[0] + 63, y1, center[2] + 63],
                );
            }
            if center[2] != prev[2] {
                let (z0, z1) = if center[2] > prev[2] {
                    (prev[2] + 64, center[2] + 63)
                } else {
                    (center[2] - 63, prev[2] - 64)
                };
                upload_world_box(
                    queue,
                    tex,
                    &self.sections,
                    [center[0] - 63, center[1] - 31, z0],
                    [center[0] + 63, center[1] + 31, z1],
                );
            }
        }
        self.last_center = Some(center);

        if !self.dirty.is_empty() {
            let min_w = [center[0] - 63, center[1] - 31, center[2] - 63];
            let max_w = [center[0] + 63, center[1] + 31, center[2] + 63];
            let dirty: Vec<SectionKey> = self.dirty.drain().collect();
            for key in dirty {
                let b0 = [
                    (key.0 * SECTION).max(min_w[0]),
                    (key.1 * SECTION).max(min_w[1]),
                    (key.2 * SECTION).max(min_w[2]),
                ];
                let b1 = [
                    (key.0 * SECTION + SECTION - 1).min(max_w[0]),
                    (key.1 * SECTION + SECTION - 1).min(max_w[1]),
                    (key.2 * SECTION + SECTION - 1).min(max_w[2]),
                ];
                if b0[0] <= b1[0] && b0[1] <= b1[1] && b0[2] <= b1[2] {
                    upload_world_box(queue, tex, &self.sections, b0, b1);
                }
            }
        }
    }
}

/// Uploads an axis-aligned world-space box `[w0, w1]` into the toroidal 3D texture,
/// splitting at wrap boundaries so each `write_texture` is contiguous.
fn upload_world_box(
    queue: &wgpu::Queue,
    tex: &wgpu::Texture,
    sections: &HashMap<SectionKey, Vec<u32>>,
    w0: [i32; 3],
    w1: [i32; 3],
) {
    let x_spans = split_wrap_spans(w0[0], w1[0], VOXEL_W);
    let y_spans = split_wrap_spans(w0[1], w1[1], VOXEL_H);
    let z_spans = split_wrap_spans(w0[2], w1[2], VOXEL_D);

    for &(wx0, wx1, tx0) in &x_spans {
        let w = (wx1 - wx0 + 1) as u32;
        for &(wy0, wy1, ty0) in &y_spans {
            let h = (wy1 - wy0 + 1) as u32;
            for &(wz0, wz1, tz0) in &z_spans {
                let d = (wz1 - wz0 + 1) as u32;
                let mut buf = vec![0u32; (w * h * d) as usize];
                for wy in wy0..=wy1 {
                    let sy = wy.div_euclid(SECTION);
                    let ly = (wy - sy * SECTION) as usize;
                    let dy = (wy - wy0) as u32;
                    for wz in wz0..=wz1 {
                        let sz = wz.div_euclid(SECTION);
                        let lz = (wz - sz * SECTION) as usize;
                        let dz = (wz - wz0) as u32;
                        for wx in wx0..=wx1 {
                            let sx = wx.div_euclid(SECTION);
                            if let Some(grid) = sections.get(&(sx, sy, sz)) {
                                let lx = (wx - sx * SECTION) as usize;
                                let v = grid[voxel_idx(lx, ly, lz)];
                                if v != 0 {
                                    let dx = (wx - wx0) as u32;
                                    buf[((dz * h + dy) * w + dx) as usize] = v;
                                }
                            }
                        }
                    }
                }
                queue.write_texture(
                    wgpu::TexelCopyTextureInfo {
                        texture: tex,
                        mip_level: 0,
                        origin: wgpu::Origin3d {
                            x: tx0 as u32,
                            y: ty0 as u32,
                            z: tz0 as u32,
                        },
                        aspect: wgpu::TextureAspect::All,
                    },
                    bytemuck::cast_slice(&buf),
                    wgpu::TexelCopyBufferLayout {
                        offset: 0,
                        bytes_per_row: Some(w * 4),
                        rows_per_image: Some(h),
                    },
                    wgpu::Extent3d {
                        width: w,
                        height: h,
                        depth_or_array_layers: d,
                    },
                );
            }
        }
    }
}

fn split_wrap_spans(a: i32, b: i32, period: i32) -> Vec<(i32, i32, i32)> {
    if a > b {
        return Vec::new();
    }
    let mut out = Vec::with_capacity(2);
    let mut cur = a;
    while cur <= b {
        let wrapped = cur & (period - 1);
        let until_wrap = cur + (period - 1 - wrapped);
        let end = b.min(until_wrap);
        out.push((cur, end, wrapped));
        cur = end + 1;
    }
    out
}
