fn sky(input: SkyInput) -> vec4<f32> {
    if (frame.dimension != 0) {
        return input.color;
    }
    return vec4<f32>(rt_sky_color(input.direction), 1.0);
}
