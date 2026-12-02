pub const Node = struct {
    next: ?*const Edge,
    weight: Weight,
};

pub const Edge = struct {
    back: ?*const Node,
};

pub const Weight = u32;
pub const Unrelated = u64;
pub const CoincidentLayout = struct { back: ?*const Node };
const NativeValue = struct { value: u16 };

pub const native = struct {
    pub const sample = struct {
        pub const Value = NativeValue;
    };
};

pub const layouts = struct {
    pub const sample = native.sample;
};
