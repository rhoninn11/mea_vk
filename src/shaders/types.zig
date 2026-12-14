const m = @import("../math.zig");
pub const shu = @import("utils.zig");

pub const MatPack = extern struct {
    model: [16]f32 = @bitCast(m.matIden()),
    view: [16]f32 = @bitCast(m.matIden()),
    proj: [16]f32 = @bitCast(m.matIden()),
};

//uniform struct
pub const GroupData = extern struct {
    // ||| added uniform, storage and texture
    osc_scale: [2]f32 = undefined,
    scale: [2]f32 = undefined,
    not_used_4d_0: [4]f32 = undefined,
    temporal: [4]f32 = undefined,
    not_used_4d_1: [4]f32 = undefined,
    // 16B alignment
    matrices: MatPack = undefined,
};

// 80B align(16)
pub const PerInstance = struct {
    offset_2d: [2]f32 = undefined,
    other_offsets: [2]f32 = undefined,
    new_usage: [4]f32 = undefined,
    offset_4d: [4]f32 = undefined,
    depth_ctrl: [4]f32 = undefined,
    srgb: [4]f32 = undefined,
};

// 16B
pub const SmolInst = struct {
    sizeing: [4]f32 = undefined,
};

const DepthControl = extern struct {
    gate: f32,
    level: f32,
    not_used_0: f32,
    not_used_1: f32,
};

pub const GridSize = struct {
    total: u32,
    w: u16,
    h: u16,

    fn g(side: u16) GridSize {
        return .{ .w = side, .h = side, .total = @as(u32, side) * @as(u32, side) };
    }

    pub inline fn asVec(self: GridSize) m.uvec2 {
        return .{ self.w, self.h };
    }

    pub const default: GridSize = g(32);
    pub const g64: GridSize = g(64);
    pub const g128: GridSize = g(128);
    pub const g256: GridSize = g(256);
};
