// Shared atmospheric sky & hash helpers for Starling Voxel RT.

fn rt_hash21(p: vec2<f32>) -> f32 {
    let p3 = fract(vec3<f32>(p.x, p.y, p.x) * 0.1031);
    let d = dot(p3, vec3<f32>(p3.y, p3.z, p3.x) + 33.33);
    return fract((p3.x + p3.y) * d);
}

fn rt_sky_color(dir: vec3<f32>) -> vec3<f32> {
    let d = normalize(dir);
    let sun = normalize(frame.sun_direction);
    let sun_h = clamp(sun.y * 2.5 + 0.25, 0.0, 1.0);
    let up = clamp(d.y, 0.0, 1.0);

    let day_zenith = vec3<f32>(0.14, 0.38, 0.85);
    let day_horizon = vec3<f32>(0.55, 0.76, 0.98);
    let night_zenith = vec3<f32>(0.015, 0.025, 0.06);
    let night_horizon = vec3<f32>(0.04, 0.06, 0.12);

    let zenith = mix(night_zenith, day_zenith, sun_h);
    let horizon = mix(night_horizon, day_horizon, sun_h);
    var sky = mix(horizon, zenith, pow(up, 0.55));

    // Warm sunset/sunrise band
    let dusk = exp(-abs(sun.y) * 5.0) * max(dot(d, sun), 0.0);
    sky = sky + vec3<f32>(1.0, 0.42, 0.14) * dusk * (1.0 - up) * 1.1;

    // Sun disk & glow
    let sun_dot = max(dot(d, sun), 0.0);
    let sun_disk = smoothstep(0.9982, 0.9994, sun_dot) * (1.0 - frame.rain * 0.85);
    let sun_glow = pow(sun_dot, 24.0) * 0.45 * sun_h * (1.0 - frame.rain * 0.7);
    sky = sky + vec3<f32>(1.0, 0.94, 0.82) * (sun_disk * 8.0 + sun_glow);

    // Rain desaturation
    let rain_sky = vec3<f32>(0.24, 0.27, 0.31) * (0.2 + 0.8 * sun_h);
    return mix(sky, rain_sky, frame.rain * 0.75);
}
