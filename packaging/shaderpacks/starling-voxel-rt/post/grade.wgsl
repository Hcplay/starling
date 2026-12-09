override bloom: bool = true;
override exposure: f32 = 1.15;
override saturation: f32 = 1.15;

fn aces_filmic(x: vec3<f32>) -> vec3<f32> {
    let a = 2.51;
    let b = 0.03;
    let c = 2.43;
    let d = 0.59;
    let e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), vec3<f32>(0.0), vec3<f32>(1.0));
}

fn post(input: PostInput) -> vec4<f32> {
    var col = input.color.rgb;
    if (bloom) {
        let texel = 2.0 / max(frame.resolution, vec2<f32>(1.0));
        var glow = vec3<f32>(0.0);
        let offsets = array<vec2<f32>, 4>(
            vec2<f32>(texel.x, 0.0),
            vec2<f32>(-texel.x, 0.0),
            vec2<f32>(0.0, texel.y),
            vec2<f32>(0.0, -texel.y)
        );
        for (var i: i32 = 0; i < 4; i = i + 1) {
            let s = textureSampleLevel(scene_color, linear_sampler, input.uv + offsets[i], 0.0).rgb;
            let excess = max(s - vec3<f32>(1.0), vec3<f32>(0.0));
            glow = glow + excess;
        }
        col = col + glow * 0.14;
    }

    col = aces_filmic(col * exposure);
    let luma = dot(col, vec3<f32>(0.2126, 0.7152, 0.0722));
    col = mix(vec3<f32>(luma), col, saturation);
    return vec4<f32>(clamp(col, vec3<f32>(0.0), vec3<f32>(1.0)), 1.0);
}
