override rt_shadows: bool = true;
override rt_reflections: bool = true;
override rt_gi: bool = true;
override rt_distance: f32 = 48.0;
override water_waves: bool = true;

fn rt_basis_dir(n: vec3<f32>, u1: f32, u2: f32) -> vec3<f32> {
    let up = select(vec3<f32>(1.0, 0.0, 0.0), vec3<f32>(0.0, 1.0, 0.0), abs(n.y) < 0.99);
    let t = normalize(cross(up, n));
    let b = cross(n, t);
    let r = sqrt(u1);
    let phi = 6.2831853 * u2;
    return normalize(t * (r * cos(phi)) + b * (r * sin(phi)) + n * sqrt(max(1.0 - u1, 0.0)));
}

fn water_normal(world_pos: vec3<f32>, base_n: vec3<f32>) -> vec3<f32> {
    if (!water_waves) {
        return base_n;
    }
    let t = frame.time * 1.6;
    let p = world_pos.xz;
    let dx = cos(p.x * 2.4 + t + sin(p.y * 1.7 - t * 0.7)) * 0.045
           + cos(p.x * 5.3 - p.y * 3.1 + t * 1.3) * 0.025;
    let dz = sin(p.y * 2.2 - t * 0.9 + cos(p.x * 1.9 + t * 0.5)) * 0.045
           + sin(p.y * 4.9 + p.x * 2.7 - t * 1.1) * 0.025;
    return normalize(base_n + vec3<f32>(dx, 0.0, dz));
}

fn shade_voxel_hit(hit: RtVoxelHit, light_dir: vec3<f32>, sun_color: vec3<f32>) -> vec3<f32> {
    if (hit.emissive > 0.5) {
        return hit.color * 2.4;
    }
    let n_dot_l = max(dot(hit.normal, light_dir), 0.0);
    let sky_amb = mix(vec3<f32>(0.12, 0.16, 0.24), vec3<f32>(0.32, 0.42, 0.58), clamp(hit.normal.y * 0.5 + 0.5, 0.0, 1.0));
    return hit.color * (sun_color * n_dot_l * 1.35 + sky_amb);
}

fn material(input: MaterialInput) -> Surface {
    let base_albedo = input.albedo.rgb * input.tint.rgb;
    let world_pos = frame.camera_position + input.position;
    let view_dir = normalize(input.position);
    let sun_dir = normalize(frame.light_direction);
    let sun_h = clamp(frame.sun_direction.y * 3.0 + 0.15, 0.0, 1.0);
    let sun_color = mix(vec3<f32>(0.16, 0.22, 0.38), vec3<f32>(1.35, 1.18, 0.96), sun_h)
                  * (1.0 - frame.rain * 0.65);

    var n = normalize(input.normal);
    let is_water = input.fluid == 1u;
    if (is_water) {
        n = water_normal(world_pos, n);
    }

    // 1. Direct sun/moon light + Ray-Traced Shadows
    let n_dot_l = max(dot(n, sun_dir), 0.0);
    var shadow = 1.0;
    if (rt_shadows && n_dot_l > 0.001 && input.light.y > 0.05) {
        let h = rt_hash21(input.screen * frame.resolution);
        let jitter = rt_basis_dir(sun_dir, 0.02 * h, fract(h * 13.7)) * 0.03;
        let shadow_dir = normalize(sun_dir + jitter);
        let occ = rt_occluded(input.position + input.normal * 0.06, shadow_dir, 0.05, rt_distance);
        shadow = 1.0 - occ;
    }
    let direct = sun_color * n_dot_l * shadow * smoothstep(0.05, 0.45, input.light.y);

    // 2. Ambient / Ray-Traced Voxel Global Illumination
    var indirect = vec3<f32>(0.08, 0.11, 0.18) * input.light.y + input.lightmap * 0.22;
    if (rt_gi) {
        let h1 = rt_hash21(input.screen * frame.resolution);
        let h2 = rt_hash21(input.screen * frame.resolution + vec2<f32>(17.3, 41.9));
        var gi_accum = vec3<f32>(0.0);
        for (var i: i32 = 0; i < 2; i = i + 1) {
            let fi = f32(i);
            let u1 = fract(h1 + fi * 0.5) * 0.85;
            let u2 = fract(h2 + fi * 0.618);
            let gi_dir = rt_basis_dir(input.normal, u1, u2);
            let gi_hit = rt_trace_voxel(input.position + input.normal * 0.06, gi_dir, 0.05, 14.0);
            if (gi_hit.hit) {
                if (gi_hit.emissive > 0.5) {
                    gi_accum = gi_accum + gi_hit.color * (2.0 / (1.0 + gi_hit.t * 0.25));
                } else {
                    let bounce_l = max(dot(gi_hit.normal, sun_dir), 0.1);
                    gi_accum = gi_accum + gi_hit.color * sun_color * bounce_l * 0.35 * input.light.y;
                }
            } else {
                gi_accum = gi_accum + rt_sky_color(gi_dir) * 0.32 * input.light.y;
            }
        }
        indirect = gi_accum * 0.5 + vec3<f32>(0.06, 0.07, 0.10) * input.light.x;
    }

    // 3. Block-light & Emissive Glow (torches, lava, glowstone, sea lanterns)
    let block_glow = pow(input.light.x, 1.6) * vec3<f32>(1.15, 0.72, 0.34);
    let emissive_boost = base_albedo * (input.emission * 2.4 + select(0.0, 1.8, input.fluid == 2u));

    var lit_color = base_albedo * (direct + indirect + block_glow + input.colored_light * 1.4) + emissive_boost;

    // 4. World-Space Ray-Traced Reflections (water + glossy/wet/translucent surfaces)
    let is_glossy = is_water || input.translucent || frame.wetness > 0.15;
    if (rt_reflections && is_glossy) {
        let cos_theta = clamp(dot(-view_dir, n), 0.0, 1.0);
        let f0 = select(0.03 * frame.wetness, 0.04, is_water || input.translucent);
        let fresnel = f0 + (1.0 - f0) * pow(1.0 - cos_theta, 5.0);
        let refl_dir = reflect(view_dir, n);
        let refl_hit = rt_trace_voxel(input.position + input.normal * 0.06, refl_dir, 0.05, rt_distance);
        var refl_color = rt_sky_color(refl_dir);
        if (refl_hit.hit) {
            refl_color = shade_voxel_hit(refl_hit, sun_dir, sun_color);
        }
        if (is_water) {
            let deep_tint = mix(vec3<f32>(0.04, 0.18, 0.26), base_albedo, 0.35);
            lit_color = mix(deep_tint * (direct + indirect + 0.15), refl_color, clamp(fresnel * 1.15, 0.18, 0.96));
            return Surface(vec4<f32>(lit_color, mix(0.62, 0.96, fresnel)));
        } else {
            let strength = select(fresnel * 0.45 * frame.wetness, fresnel * 0.65, input.translucent);
            lit_color = mix(lit_color, refl_color, clamp(strength, 0.0, 0.75));
        }
    }

    return Surface(vec4<f32>(lit_color, input.albedo.a * input.tint.a));
}
