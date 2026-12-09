override bloom: bool = true;
override exposure: f32 = 1.10;
override saturation: f32 = 1.12;

fn bloom_extract(uv: vec2<f32>) -> vec3<f32> {
    let s = rt_to_linear(textureSampleLevel(scene_color, linear_sampler, uv, 0.0).rgb);
    let lum = dot(s, vec3<f32>(0.2126, 0.7152, 0.0722));
    let w = smoothstep(0.54, 0.92, lum);
    return s * w;
}

fn post(input: PostInput) -> vec4<f32> {
    var col = rt_to_linear(input.color.rgb);

    if (bloom) {
        let texel = 1.0 / max(frame.resolution, vec2<f32>(1.0));
        let r1 = texel * 2.2;
        let r2 = texel * 5.5;
        var glow = vec3<f32>(0.0);
        glow = glow + bloom_extract(input.uv + vec2<f32>(r1.x, 0.0));
        glow = glow + bloom_extract(input.uv - vec2<f32>(r1.x, 0.0));
        glow = glow + bloom_extract(input.uv + vec2<f32>(0.0, r1.y));
        glow = glow + bloom_extract(input.uv - vec2<f32>(0.0, r1.y));
        glow = glow + bloom_extract(input.uv + vec2<f32>(r2.x, r2.y)) * 0.7;
        glow = glow + bloom_extract(input.uv + vec2<f32>(-r2.x, r2.y)) * 0.7;
        glow = glow + bloom_extract(input.uv + vec2<f32>(r2.x, -r2.y)) * 0.7;
        glow = glow + bloom_extract(input.uv + vec2<f32>(-r2.x, -r2.y)) * 0.7;
        col = col + glow * 0.065;
    }

    col = col * exposure;
    // Gentle highlight shoulder compression after bloom/exposure without double-tonemapping darks
    col = col / (vec3<f32>(1.0) + max(col - vec3<f32>(0.82), vec3<f32>(0.0)) * 0.95);

    let luma = dot(col, vec3<f32>(0.2126, 0.7152, 0.0722));
    col = mix(vec3<f32>(luma), col, saturation);
    let out_srgb = rt_to_srgb(clamp(col, vec3<f32>(0.0), vec3<f32>(1.0)));
    return vec4<f32>(clamp(out_srgb, vec3<f32>(0.0), vec3<f32>(1.0)), 1.0);
}
