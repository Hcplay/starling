fn sky(input: SkyInput) -> vec4<f32> {
    if (frame.dimension != 0) {
        return input.color;
    }
    let lin = rt_sky_color_linear(input.direction);
    return vec4<f32>(rt_to_srgb(rt_aces(lin)), 1.0);
}
