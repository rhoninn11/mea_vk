const std = @import("std");
const m = @import("../math.zig");

const sht = @import("../shaders/types.zig");
const shu = @import("../shaders/utils.zig");
const meagen = @import("../gen/meagen.pb.zig");
const utils = @import("../utils.zig");
const files = @import("../files.zig");

const synth = @import("synth.zig");

// proto IO
pub fn protoRead(io: std.Io, gpa: std.mem.Allocator, filepath: []const u8) !meagen.Image {
    var read_buffer: [8096]u8 = undefined;

    const cwd = std.Io.Dir.cwd();
    const serdesfile = try cwd.openFile(io, filepath, .{});
    defer serdesfile.close(io);

    var rader = serdesfile.reader(io, &read_buffer);
    return meagen.Image.decode(&rader.interface, gpa);
}

pub fn protoWrite(io: std.Io, gpa: std.mem.Allocator, m_img: meagen.Image, path: []const u8) !void {
    var for_io_buffer: [4096]u8 = undefined;
    const protfile = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer protfile.close(io);

    var w = protfile.writer(io, &for_io_buffer);
    const wio = &w.interface;

    try m_img.encode(wio, gpa);
}
// -----

pub inline fn info(g: sht.GridSize, t: meagen.ImgType) meagen.ImgInfo {
    return meagen.ImgInfo{
        .width = g.w,
        .height = g.h,
        .img_type = t,
    };
}

pub fn monoZeroLike(gpa: std.mem.Allocator, like: *const meagen.Image) !meagen.Image {
    var header = like.info.?;
    const bytes = header.height * header.width;
    header.img_type = .MONO;

    const pix = try gpa.alloc(u8, bytes);
    @memset(pix, 0);

    return meagen.Image{
        .info = header,
        .pixels = pix,
    };
}

pub const DualImageData = struct {
    raw_data: meagen.Image,
    layer_data: meagen.Image,

    pub fn initDummy(gpa: std.mem.Allocator) !DualImageData {
        var raw_synth = try synth.xyTrygHdr(gpa, shu.xyGrid(256, 880), 1);
        errdefer raw_synth.deinit(gpa);

        return .{
            .raw_data = raw_synth,
            .layer_data = try synth.genLayers(gpa, &raw_synth.info.?),
        };
    }

    pub fn initProto(io: std.Io, gpa: std.mem.Allocator, pbfr_files: []const []const u8) !DualImageData {
        std.debug.assert(pbfr_files.len > 0);

        const filepath = pbfr_files[0];
        std.debug.print("reading {s} {d}\n", .{ filepath, pbfr_files.len });
        var scann = try protoRead(io, gpa, filepath);
        errdefer scann.deinit(gpa);

        const fresh = DualImageData{
            .raw_data = scann,
            .layer_data = switch (pbfr_files.len) {
                1 => try monoZeroLike(gpa, &scann),
                2 => try protoRead(io, gpa, pbfr_files[1]),
                else => unreachable,
            },
        };
        const debug: bool = true;
        if (debug) {
            std.debug.print("raw: {s}, layers: {s}\n", //
                .{ @tagName(imgType(fresh.raw_data)), @tagName(imgType(fresh.layer_data)) });
        }

        return fresh;
    }

    //

    pub fn deinit(self: *DualImageData, gpa: std.mem.Allocator) void {
        self.raw_data.deinit(gpa);
        self.layer_data.deinit(gpa);
    }
};

inline fn imgType(_img: meagen.Image) meagen.ImgType {
    return _img.info.?.img_type;
}

pub fn LoadMany(io: std.Io, gpa: std.mem.Allocator, prefix: []const u8) !ManyLayers {
    var for_strings: [512]u8 = undefined;

    // const zip = files.zipSearch(io, gpa, prefix, &.{".serdes"});
    const zip = files.zipSearch(io, gpa, prefix, &.{ ".serdes", ".serdes.mono" });
    var unzip = zip catch {
        std.debug.print("!!! not even one found\n", .{});
        const frame_num = ManyLayers.TEST_LIMIT;
        const frame_size = shu.xyGrid(256, 880);

        var frames: std.ArrayList(meagen.Image) = try .initCapacity(gpa, frame_num * 2);
        defer frames.deinit(gpa);
        defer for (frames.items) |*item| {
            item.deinit(gpa);
        };

        for (0..frame_num) |i| {
            const prog = m.progres(i, frame_num);

            var _fba = std.heap.FixedBufferAllocator.init(for_strings[0..]);
            const fba = _fba.allocator();
            const basename = try std.fmt.allocPrint(fba, "frame_{d:0>4}.serdes", .{i});

            const hdr_path = try std.fs.path.join(fba, &.{ prefix, basename });
            const mono_path = try std.fmt.allocPrint(fba, "{s}{s}", .{ hdr_path, ".mono" });

            // const hdr_img = try ridgesHdr(gpa, frame_size, 1);
            const hdr_img = try synth.ridgesHdr(gpa, frame_size, prog);
            // const mono_img = try ridgesMono(gpa, frame_size, 0);
            const mono_img = try synth.ridgesMono(gpa, frame_size, prog);

            try protoWrite(io, gpa, hdr_img, hdr_path);
            try protoWrite(io, gpa, mono_img, mono_path);
            try frames.append(gpa, hdr_img);
            try frames.append(gpa, mono_img);

            std.debug.print("+++ prog {d:.2} saved to {s}\n", //
                .{ prog, mono_path });
        }

        return cases.justRestart;
    };
    errdefer unzip.deinit(gpa);
    return try ManyLayers.init(io, gpa, unzip);
}

pub const cases = error{
    justRestart,
};

const proto = @import("proto.zig");
pub const ManyLayers = struct {
    pub const TEST_LIMIT: u8 = 16;
    layers: []DualImageData,
    ziped: files.ZippedFiles,
    current: u8,
    count: u8,

    pub fn deinit(self: *ManyLayers, gpa: std.mem.Allocator) void {
        for (self.layers) |*layer| {
            layer.deinit(gpa);
        }
        gpa.free(self.layers);
        self.ziped.deinit(gpa);
    }

    fn init(io: std.Io, gpa: std.mem.Allocator, ziped: files.ZippedFiles) !ManyLayers {
        const n = @min(ziped.file_sets.len, TEST_LIMIT);
        const many = try gpa.alloc(DualImageData, n);
        errdefer gpa.free(many);

        var ready: u8 = 0;
        errdefer for (0..ready) |i| many[i].deinit(gpa);

        for (0..n) |i| {
            many[i] = try DualImageData.initProto(io, gpa, ziped.file_sets[i]);
            ready = @intCast(i);
        }

        return ManyLayers{
            .layers = many,
            .ziped = ziped,
            .current = 0,
            .count = @intCast(n),
        };
    }

    pub fn LetsLook(xd: *ManyLayers, area_sz: sht.GridSize) proto.LookingGlass {
        const from = &xd.layers[0];

        std.debug.assert(from.raw_data.info.?.img_type == meagen.ImgType.HDR);
        std.debug.assert(from.layer_data.info.?.img_type == meagen.ImgType.MONO);

        const src = &from.raw_data.info.?;

        var glass = proto.LookingGlass{
            .pos = .{ 0, 0 },
            .win_sz = area_sz,
            .scan_raw = &from.raw_data,
            .scan_lyr = &from.layer_data,
            .img_sz = sht.shu.xyGrid(@intCast(src.width), @intCast(src.height)),
            .sliders = undefined,
            .layers = xd,
        };

        glass.sliders[m.X] = .init(0, m.u16cast(glass.limX(glass.scan_raw)));
        glass.sliders[m.Y] = .init(0, m.u16cast(glass.limY(glass.scan_raw)));

        return glass;
    }
};
