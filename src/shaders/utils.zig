const sht = @import("types.zig");
const std = @import("std");
const m = @import("../math.zig");

pub fn gridI(grid: sht.GridSize, x: usize, y: usize) usize {
    const cols = @as(usize, @intCast(grid.w));
    const x_ = if (x >= cols) cols - 1 else x;

    const rows = @as(usize, @intCast(grid.h));
    const y_ = if (y >= rows) rows - 1 else y;

    return cols * y_ + x_;
}

pub fn xyGrid(x: u16, y: u16) sht.GridSize {
    return sht.GridSize{
        .total = @as(u32, x) * @as(u32, y),
        .w = x,
        .h = y,
    };
}

pub fn gridAspect(grid: sht.GridSize) f32 {
    return m.floaty(grid.w) / m.floaty(grid.h);
}

pub fn printGrid(g: *const sht.GridSize, prefix: []const u8) void {
    std.debug.print("{s} w({d}) h({d}) total({d})\n", .{ prefix, g.w, g.h, g.total });
}

pub fn asVec2(grid: sht.GridSize) m.vec2 {
    return m.vec2{ m.floaty(grid.w), m.floaty(grid.h) };
}

pub fn asScaledIvec2(grid: sht.GridSize, scale: m.vec2) m.ivec2 {
    const scaled = scale * asVec2(grid);
    return m.ivec2{
        @intCast(m.uinty(scaled[0])),
        @intCast(m.uinty(scaled[1])),
    };
}
