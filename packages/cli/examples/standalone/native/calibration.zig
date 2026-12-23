pub fn scale(value: f64, factor: f64) callconv(.c) f64 {
    return value * factor;
}
