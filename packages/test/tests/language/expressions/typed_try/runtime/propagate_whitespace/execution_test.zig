const check = @import("capture_check");

test "try !flag captures negated false flag while try! yields scalar directly" {
    try check.output(2, 12, 1);
}

test "try !flag captures negated true flag without treating ! as propagation" {
    try check.output(10, 10, 1);
}

test "try! propagates NativeFailure after try !flag capture succeeds" {
    try check.failure(0, error.NativeFailure, 1);
}
