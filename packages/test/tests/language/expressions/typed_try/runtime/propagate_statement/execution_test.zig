const check = @import("capture_check");

test "standalone try! void statement executes once and continues on success" {
    try check.output(2, 3, 1);
}

test "standalone try! void statement propagates NativeFailure" {
    try check.failure(0, error.NativeFailure, 1);
}
