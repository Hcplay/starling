// Shared linear-HDR color space, active celestial lighting, and sky dome helpers.

fn rt_hash21(p: vec2<f32>) -> f32 {
    let p3 = fract(vec3<f32>(p.x, p.y, p.x) * 0.1031);
    let d = dot(p3, vec3<f32>(p3.y, p3.z, p3.x) + 33.33);
    return fract((p3.x + p3.y) * d);
}

fn rt_noise2(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    let a = rt_hash21(i);
    let b = rt_hash21(i + vec2<f32>(1.0, 0.0));
    let c = rt_hash21(i + vec2<f32>(0.0, 1.0));
    let d = rt_hash21(i + vec2<f32>(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

fn rt_fbm2(p: vec2<f32>) -> f32 {
    var v = 0.0;
    v = v + 0.60 * rt_noise2(p);
    v = v + 0.30 * rt_noise2(p * 2.13 + vec2<f32>(17.1, 31.7));
    v = v + 0.10 * rt_noise2(p * 4.37 - vec2<f32>(9.4, 13.2));
    return v;
}

fn rt_to_linear(c: vec3<f32>) -> vec3<f32> {
    let safe = select(vec3<f32>(0.0), c, c > vec3<f32>(0.0));
    return pow(safe, vec3<f32>(2.2));
}

fn rt_to_srgb(c: vec3<f32>) -> vec3<f32> {
    let safe = select(vec3<f32>(0.0), c, c > vec3<f32>(0.0));
    return pow(safe, vec3<f32>(1.0 / 2.2));
}

fn rt_aces(x: vec3<f32>) -> vec3<f32> {
    let a = 2.51;
    let b = 0.03;
    let c = 2.43;
    let d = 0.59;
    let e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), vec3<f32>(0.0), vec3<f32>(1.0));
}

fn rt_light_dir() -> vec3<f32> {
    let is_day = frame.sun_direction.y > -0.05;
    return normalize(select(frame.moon_direction, frame.sun_direction, is_day));
}

fn rt_sun_color_linear() -> vec3<f32> {
    let sun_y = frame.sun_direction.y;
    let is_day = sun_y > -0.05;
    let day_elev = clamp(sun_y * 2.8, 0.0, 1.0);
    let dusk_col = vec3<f32>(2.6, 1.15, 0.42);
    let noon_col = vec3<f32>(3.35, 3.12, 2.82);
    let day_col = mix(dusk_col, noon_col, smoothstep(0.0, 0.55, day_elev));
    let horizon_fade = smoothstep(-0.05, 0.08, sun_y);

    let moon_fade = smoothstep(-0.02, 0.15, frame.moon_direction.y);
    let night_col = vec3<f32>(0.14, 0.21, 0.40) * moon_fade;

    let base = select(night_col, day_col * horizon_fade, is_day);
    return base * (1.0 - frame.rain * 0.72);
}

fn rt_sky_color_linear(dir: vec3<f32>) -> vec3<f32> {
    if (frame.dimension != 0) {
        return rt_to_linear(frame.sky_color);
    }
    let d = normalize(dir);
    let sun = normalize(frame.sun_direction);
    let moon = normalize(frame.moon_direction);
    let sun_h = clamp(sun.y * 2.4 + 0.22, 0.0, 1.0);
    let up = clamp(d.y, 0.0, 1.0);

    let day_zenith = vec3<f32>(0.06, 0.22, 0.68);
    let day_horizon = vec3<f32>(0.38, 0.64, 0.96);
    let night_zenith = vec3<f32>(0.004, 0.008, 0.026);
    let night_horizon = vec3<f32>(0.015, 0.028, 0.065);

    let zenith = mix(night_zenith, day_zenith, sun_h);
    let horizon = mix(night_horizon, day_horizon, sun_h);
    var sky = mix(horizon, zenith, pow(up, 0.52));

    // Golden sunset/sunrise Rayleigh scattering band
    let dusk_band = exp(-abs(sun.y) * 5.2) * pow(max(dot(d, sun), 0.0), 2.5);
    sky = sky + vec3<f32>(1.65, 0.55, 0.14) * dusk_band * (1.0 - up * 0.75);

    // Soft procedural cirrus/cumulus wisps above horizon
    if (d.y > 0.03) {
        let cloud_uv = d.xz / (d.y + 0.18) * 1.45 + vec2<f32>(frame.time * 0.012, frame.time * 0.004);
        let c_density = smoothstep(0.52, 0.84, rt_fbm2(cloud_uv));
        let horizon_fade = smoothstep(0.03, 0.22, d.y);
        let cloud_lit = mix(vec3<f32>(0.03, 0.04, 0.08), vec3<f32>(1.25, 1.18, 1.12), sun_h)
                      + vec3<f32>(0.9, 0.35, 0.12) * exp(-abs(sun.y) * 4.5);
        sky = mix(sky, cloud_lit, c_density * horizon_fade * 0.55 * (1.0 - frame.rain * 0.6));
    }

    // Sun disk & atmospheric halo
    let sun_dot = max(dot(d, sun), 0.0);
    let sun_vis = smoothstep(-0.08, 0.05, sun.y) * (1.0 - frame.rain * 0.88);
    let sun_disk = smoothstep(0.9986, 0.9994, sun_dot) * 14.0;
    let sun_glow = pow(sun_dot, 32.0) * 0.65 + pow(sun_dot, 6.0) * 0.10;
    sky = sky + vec3<f32>(1.0, 0.90, 0.72) * (sun_disk + sun_glow) * sun_vis;

    // Moon disk & subtle cool halo at night
    let moon_dot = max(dot(d, moon), 0.0);
    let moon_vis = smoothstep(0.0, 0.12, moon.y) * (1.0 - sun_h) * (1.0 - frame.rain * 0.85);
    let moon_disk = smoothstep(0.9988, 0.9995, moon_dot) * 1.8;
    let moon_glow = pow(moon_dot, 48.0) * 0.14;
    sky = sky + vec3<f32>(0.68, 0.80, 1.0) * (moon_disk + moon_glow) * moon_vis;

    // Rain overcast blend
    let rain_sky = vec3<f32>(0.14, 0.17, 0.21) * (0.12 + 0.88 * sun_h);
    return mix(sky, rain_sky, frame.rain * 0.78);
}
