const abi = @import("zxc_abi");
pub const bits = @bitSizeOf(@FieldType(abi.layouts.sample.Value, "value"));
