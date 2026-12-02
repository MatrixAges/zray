const check = @import("capture_check");

test "outer try receives success value through a try! helper" {
    try check.output(2, 7, 1);
}

test "outer try catches NativeFailure propagated through a try! helper" {
    try check.output(0, 101, 1);
}

test "outer try catches MissingValue propagated through a try! helper" {
    try check.output(1, 102, 1);
}
