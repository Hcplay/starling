override rt_shadows: bool = true;
override rt_reflections: bool = true;
override rt_gi: bool = true;
override rt_distance: f32 = 48.0;
override pbr_normals: bool = true;
override gi_strength: f32 = 1.0;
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
    let t = frame.time * 1.5;
    let p = world_pos.xz;
    let w1 = sin(dot(p, vec2<f32>(1.45, 0.95)) + t);
    let w2 = cos(dot(p, vec2<f32>(-0.90, 1.65)) - t * 0.85);
    let w3 = sin(dot(p, vec2<f32>(3.10, -2.35)) + t * 1.40);
    let w4 = cos(dot(p, vec2<f32>(4.70, 3.80)) - t * 1.90);
    let dx = w1 * 0.026 + w2 * 0.018 + w3 * 0.011 + w4 * 0.006;
    let dz = w2 * 0.026 - w1 * 0.016 + w3 * 0.011 - w4 * 0.006;
    return normalize(base_n + vec3<f32>(dx, 0.0, dz));
}

fn rt_ggx_specular(
    n: vec3<f32>,
    v: vec3<f32>,
    l: vec3<f32>,
    roughness: f32,
    f0: vec3<f32>,
) -> vec3<f32> {
    let n_dot_l = max(dot(n, l), 0.0);
    let n_dot_v = max(dot(n, v), 0.001);
    if (n_dot_l <= 0.0) {
        return vec3<f32>(0.0);
    }
    let h = normalize(l + v);
    let n_dot_h = max(dot(n, h), 0.0);
    let v_dot_h = max(dot(v, h), 0.0);
    let a = max(roughness * roughness, 0.008);
    let a2 = a * a;
    let d_denom = (n_dot_h * n_dot_h) * (a2 - 1.0) + 1.0;
    let d = a2 / (3.14159265 * d_denom * d_denom);
    let k = roughness + 1.0;
    let g_k = (k * k) * 0.125;
    let g1_v = n_dot_v / (n_dot_v * (1.0 - g_k) + g_k);
    let g1_l = n_dot_l / (n_dot_l * (1.0 - g_k) + g_k);
    let g = g1_v * g1_l;
    let f = f0 + (1.0 - f0) * pow(1.0 - v_dot_h, 5.0);
    return min((d * g * f) / (4.0 * n_dot_v * n_dot_l + 0.0005), vec3<f32>(12.0));
}

fn shade_voxel_hit(
    hit: RtVoxelHit,
    light_dir: vec3<f32>,
    sun_color: vec3<f32>,
    sky_vis: f32,
) -> vec3<f32> {
    let hit_col = rt_to_linear(hit.color);
    if (hit.emissive > 0.5) {
        return hit_col * 3.8;
    }
    if (hit.is_water) {
        return hit_col * (sun_color * 0.35 * sky_vis + vec3<f32>(0.12, 0.24, 0.36) * sky_vis);
    }
    let n_dot_l = max(dot(hit.normal, light_dir), 0.0);
    let sky_amb = mix(
        vec3<f32>(0.04, 0.06, 0.10),
        vec3<f32>(0.18, 0.28, 0.48),
        clamp(hit.normal.y * 0.5 + 0.5, 0.0, 1.0)
    ) * (0.15 + 0.85 * sky_vis);
    return hit_col * (sun_color * n_dot_l * 0.85 * sky_vis + sky_amb);
}

fn material(input: MaterialInput) -> Surface {
    let raw_albedo = input.albedo.rgb * input.tint.rgb;
    let albedo = rt_to_linear(raw_albedo);
    let world_pos = frame.camera_position + input.position;
    let dist = length(input.position);
    let view_to_cam = normalize(-input.position);
    let view_dir = -view_to_cam;
    let light_dir = rt_light_dir();
    let sun_color = rt_sun_color_linear();

    let face_n = normalize(input.normal);
    var n = face_n;
    let is_water = input.fluid == 1u;
    let is_lava = input.fluid == 2u;

    // 1. PBR properties (LabPBR when provided, else smart material classification + micro-relief)
    var roughness: f32 = 0.78;
    var metallic: f32 = 0.0;
    var f0_scalar: f32 = 0.03;
    var pbr_ao: f32 = 1.0;
    var pbr_emission: f32 = 0.0;

    if (is_water) {
        n = water_normal(world_pos, face_n);
        roughness = 0.04;
        f0_scalar = 0.02;
    } else if (block_pbr_maps()) {
        let nm = block_normal_map(input.uv);
        let sm = block_specular_map(input.uv);
        let tangent = input.tangent.xyz;
        let bitangent = cross(face_n, tangent) * input.tangent.w;
        let ts_n = vec3<f32>(nm.xy * 2.0 - 1.0, sqrt(max(1.0 - dot(nm.xy * 2.0 - 1.0, nm.xy * 2.0 - 1.0), 0.0)));
        if (pbr_normals) {
            n = normalize(tangent * ts_n.x + bitangent * ts_n.y + face_n * ts_n.z);
        }
        pbr_ao = nm.b;
        roughness = clamp(pow(1.0 - sm.r, 2.0), 0.04, 0.95);
        if (sm.g >= 229.5 / 255.0) {
            metallic = 1.0;
        } else {
            f0_scalar = max(sm.g, 0.025);
        }
        pbr_emission = select(sm.a, 0.0, sm.a > 0.996);
    } else {
        // Material ID classification from horizon-shaders.toml
        let mat = input.material;
        let tex_luma = dot(albedo, vec3<f32>(0.2126, 0.7152, 0.0722));
        if (mat == 1u) {
            // Metals (iron, gold, diamond, emerald, copper, netherite)
            metallic = 0.92;
            roughness = mix(0.24, 0.10, smoothstep(0.15, 0.75, tex_luma));
        } else if (mat == 2u || input.translucent) {
            // Polished stone, quartz, obsidian, ice, glass
            roughness = select(0.14, 0.06, input.translucent);
            f0_scalar = 0.05;
        } else if (mat == 3u) {
            // Ores: sparkling metallic flecks where pixel stands out from stone
            let max_c = max(raw_albedo.r, max(raw_albedo.g, raw_albedo.b));
            let min_c = min(raw_albedo.r, min(raw_albedo.g, raw_albedo.b));
            let fleck = smoothstep(0.10, 0.35, max_c - min_c) + smoothstep(0.58, 0.85, max_c);
            metallic = clamp(fleck * 0.85, 0.0, 0.90);
            roughness = mix(0.74, 0.16, clamp(fleck, 0.0, 1.0));
        } else if (mat == 4u) {
            // Foliage
            roughness = 0.72;
        } else if (mat == 6u) {
            // Stone, brick, planks
            roughness = 0.68;
            f0_scalar = 0.035;
        }

        // Procedural micro-bevel normal relief from block texture luminance gradient
        if (pbr_normals && mat != 4u && dist < 28.0) {
            let step_uv = 1.0 / max(block_texture_size(), vec2<f32>(16.0));
            let c0 = dot(albedo, vec3<f32>(0.299, 0.587, 0.114));
            let cx = dot(rt_to_linear(block_texture(input.uv + vec2<f32>(step_uv.x, 0.0)).rgb * input.tint.rgb), vec3<f32>(0.299, 0.587, 0.114));
            let cy = dot(rt_to_linear(block_texture(input.uv + vec2<f32>(0.0, step_uv.y)).rgb * input.tint.rgb), vec3<f32>(0.299, 0.587, 0.114));
            let strength = select(0.20, 0.32, mat == 1u || mat == 3u || mat == 6u) / (1.0 + dist * 0.08);
            let tangent = input.tangent.xyz;
            let bitangent = cross(face_n, tangent) * input.tangent.w;
            n = normalize(face_n + tangent * ((c0 - cx) * strength) + bitangent * ((c0 - cy) * strength));
        }

        // Dynamic rain puddles on upward outdoor surfaces
        if (frame.wetness > 0.05 && face_n.y > 0.7 && input.light.y > 0.65) {
            let puddle = smoothstep(0.46, 0.74, rt_fbm2(world_pos.xz * 0.35)) * frame.wetness;
            roughness = mix(roughness, 0.06, puddle * 0.90);
            f0_scalar = mix(f0_scalar, 0.045, puddle);
        }
    }

    let f0 = mix(vec3<f32>(f0_scalar), albedo, metallic);
    let ray_origin = input.position + face_n * 0.03;
    let sky_mask = smoothstep(0.02, 0.30, input.light.y);

    // 2. Direct sun/moon light + crisp Ray-Traced Shadows + GGX Specular
    let n_dot_l = max(dot(n, light_dir), 0.0);
    var shadow = 1.0;
    if (rt_shadows && n_dot_l > 0.001 && sky_mask > 0.01) {
        let occ = rt_occluded(ray_origin, light_dir, 0.02, rt_distance);
        shadow = 1.0 - occ;
    }

    let direct_diffuse = sun_color * n_dot_l * shadow * sky_mask * (1.0 - metallic);
    let direct_spec = rt_ggx_specular(n, view_to_cam, light_dir, roughness, f0)
                    * sun_color * n_dot_l * shadow * sky_mask;

    // Foliage subsurface backlight when looking toward sun
    var sss = vec3<f32>(0.0);
    if (input.material == 4u && sky_mask > 0.05) {
        let back_dot = pow(max(dot(view_dir, light_dir), 0.0), 4.0);
        sss = albedo * sun_color * back_dot * 0.38 * sky_mask;
    }

    // 3. Voxel Global Illumination (sky occlusion + colored bounce light + emissive bounce)
    let sky_hemi = mix(
        vec3<f32>(0.03, 0.04, 0.07),
        vec3<f32>(0.14, 0.24, 0.46),
        clamp(n.y * 0.5 + 0.5, 0.0, 1.0)
    ) * sky_mask;

    var indirect = sky_hemi * 0.45 + vec3<f32>(0.012, 0.014, 0.020);
    if (rt_gi) {
        let gi_range = min(rt_distance, 18.0);
        let u1_arr = array<f32, 4>(0.14, 0.45, 0.62, 0.80);
        let u2_arr = array<f32, 4>(0.125, 0.375, 0.625, 0.875);
        let ray_count = select(2, 4, dist < 42.0);
        var gi_accum = vec3<f32>(0.0);
        for (var i: i32 = 0; i < ray_count; i = i + 1) {
            let gi_dir = rt_basis_dir(face_n, u1_arr[i], u2_arr[i]);
            let gi_hit = rt_trace_solid(ray_origin, gi_dir, 0.02, gi_range);
            if (gi_hit.hit) {
                let hit_lin = rt_to_linear(gi_hit.color);
                if (gi_hit.emissive > 0.5) {
                    let atten = 1.0 / (1.0 + gi_hit.t * gi_hit.t * 0.14);
                    gi_accum = gi_accum + hit_lin * (3.6 * atten * gi_strength);
                } else {
                    let bounce_l = max(dot(gi_hit.normal, light_dir), 0.0);
                    let ao_term = smoothstep(0.0, 2.2, gi_hit.t);
                    gi_accum = gi_accum + hit_lin * (sun_color * bounce_l * 0.42 * sky_mask + vec3<f32>(0.02)) * (0.35 + 0.65 * ao_term) * gi_strength;
                }
            } else {
                gi_accum = gi_accum + rt_sky_color_linear(gi_dir) * (0.28 * sky_mask);
            }
        }
        indirect = gi_accum / f32(ray_count) + vec3<f32>(0.008, 0.010, 0.015);
    }

    // 4. Colored Block Lights & Emissive Sources
    let flood_light = block_light_color(input.position);
    let block_col = mix(
        vec3<f32>(1.0, 0.58, 0.22),
        rt_to_linear(flood_light.rgb),
        clamp(flood_light.a * 2.0, 0.0, 1.0)
    );
    let block_glow = pow(input.light.x, 1.8) * block_col * 1.45
                   + rt_to_linear(input.colored_light) * 1.8;

    let tex_bright = smoothstep(0.16, 0.65, dot(albedo, vec3<f32>(0.2126, 0.7152, 0.0722)));
    let emissive_boost = albedo * (
        input.emission * mix(0.6, 4.2, tex_bright)
        + pbr_emission * 4.0
        + select(0.0, 4.2, is_lava)
    );

    var lit_color = albedo * (direct_diffuse + (indirect + block_glow) * pbr_ao * (1.0 - metallic * 0.85))
                  + direct_spec
                  + sss
                  + emissive_boost;

    // 5. World-Space Ray-Traced Reflections + Beer-Lambert Water Refraction
    let cos_theta = clamp(dot(view_to_cam, n), 0.0, 1.0);
    let fresnel_vec = f0 + (1.0 - f0) * pow(1.0 - cos_theta, 5.0);
    let fresnel = max(fresnel_vec.r, max(fresnel_vec.g, fresnel_vec.b));
    let needs_rt_refl = rt_reflections && (is_water || input.translucent || metallic > 0.25 || roughness < 0.38);

    if (needs_rt_refl) {
        let refl_dir = reflect(view_dir, n);
        let refl_hit = rt_trace_voxel_ex(
            ray_origin,
            refl_dir,
            0.02,
            rt_distance,
            is_water || input.translucent
        );
        var refl_color = rt_sky_color_linear(refl_dir) * sky_mask;
        if (refl_hit.hit) {
            refl_color = shade_voxel_hit(refl_hit, light_dir, sun_color, sky_mask);
        }

        if (is_water) {
            let op_size = vec2<f32>(textureDimensions(opaque_depth));
            let base_texel = vec2<i32>(clamp(input.screen * op_size, vec2<f32>(0.0), op_size - 1.0));
            let bg_depth = textureLoad(opaque_depth, base_texel, 0);
            let clip_bg = vec4<f32>(input.screen.x * 2.0 - 1.0, 1.0 - input.screen.y * 2.0, bg_depth, 1.0);
            let view_bg = frame.projection_inverse * clip_bg;
            let bg_pos = (frame.view_inverse * vec4<f32>(view_bg.xyz / view_bg.w, 0.0)).xyz;
            var water_dist = select(18.0, max(length(bg_pos) - dist, 0.0), bg_depth > 0.0001);
            if (frame.eye_in == 1u) {
                water_dist = min(water_dist, 2.5);
            }

            // Beer-Lambert depth absorption + refracted seabed via opaque_color
            let has_opaque = any(textureDimensions(opaque_color) > vec2<u32>(1u));
            var refracted = albedo * vec3<f32>(0.06, 0.32, 0.42) * (direct_diffuse + indirect + 0.06);
            if (has_opaque) {
                let refr_uv = clamp(input.screen + n.xz * min(water_dist * 0.012, 0.026), vec2<f32>(0.0), vec2<f32>(1.0));
                let refr_texel = vec2<i32>(clamp(refr_uv * op_size, vec2<f32>(0.0), op_size - 1.0));
                let refr_depth = textureLoad(opaque_depth, refr_texel, 0);
                let water_clip = frame.projection * frame.view * vec4<f32>(input.position, 1.0);
                let water_z = water_clip.z / water_clip.w;
                let use_texel = select(base_texel, refr_texel, refr_depth <= water_z + 1e-4);
                let bg_col = rt_to_linear(textureLoad(opaque_color, use_texel, 0).rgb);

                // Subtle shallow-water sun caustics shimmer
                let caustic_p = bg_pos.xz + frame.camera_position.xz;
                let caustic = pow(rt_noise2(caustic_p * 2.2 + vec2<f32>(frame.time * 0.9, -frame.time * 0.7)), 3.0)
                            * (1.0 - smoothstep(0.5, 7.0, water_dist)) * shadow * sky_mask;
                let absorption = exp(-water_dist * vec3<f32>(0.42, 0.14, 0.08));
                let scatter = albedo * vec3<f32>(0.05, 0.34, 0.44) * (sun_color * (0.25 + 0.55 * shadow) * sky_mask + indirect + block_glow);
                refracted = (bg_col + bg_col * caustic * sun_color * 0.55) * absorption + scatter * (vec3<f32>(1.0) - absorption);
            }

            let water_fresnel = clamp(fresnel * 1.15 + 0.04, 0.06, 0.98);
            lit_color = mix(refracted, refl_color, water_fresnel) + direct_spec;
            let out_alpha = select(mix(0.68, 0.96, water_fresnel), 1.0, has_opaque);
            return Surface(vec4<f32>(rt_to_srgb(rt_aces(lit_color)), out_alpha));
        } else if (metallic > 0.25) {
            let refl_tint = mix(vec3<f32>(1.0), albedo, metallic);
            let gloss = 1.0 - roughness;
            lit_color = mix(lit_color, refl_color * refl_tint + direct_spec, clamp(fresnel * gloss * 0.88, 0.0, 0.90));
        } else {
            let gloss = 1.0 - roughness;
            let strength = select(fresnel * gloss * 0.82, clamp(fresnel * 1.15, 0.12, 0.85), input.translucent);
            lit_color = mix(lit_color, refl_color, strength);
        }
    } else if (!is_water && roughness < 0.85) {
        // Cheap ambient sky Fresnel sheen on matte/semi-rough blocks
        let env_sky = rt_sky_color_linear(reflect(view_dir, n)) * sky_mask;
        lit_color = lit_color + env_sky * fresnel_vec * (1.0 - roughness) * 0.28;
    }

    return Surface(vec4<f32>(rt_to_srgb(rt_aces(lit_color)), input.albedo.a * input.tint.a));
}
