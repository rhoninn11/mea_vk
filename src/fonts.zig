const std = @import("std");
const tt = @import("stbtt");

const hmm = @import("oct");

const files = @import("files.zig");
const dset = @import("dset.zig");
const m = @import("math.zig");

const frame = @import("main/frame.zig");
const sht = @import("shaders/types.zig");
const shu = @import("shaders/utils.zig");
const meagen = @import("gen/meagen.pb.zig");

// TODO: ok, now i know what is this sizing for, so i can name it better
// tylko jaką nazwę tutaj dać?
pub const GlyphSz = struct {
    w: c_int = 0,
    h: c_int = 0,
    x_off: c_int = 0,
    y_off: c_int = 0,

    pub fn gSize(self: *const GlyphSz) sht.GridSize {
        return sht.GridSize{
            .h = @intCast(self.h),
            .w = @intCast(self.w),
            .total = @intCast(self.w * self.h),
        };
    }

    pub inline fn empty(self: *const GlyphSz) bool {
        return self.w == 0 or self.h == 0;
    }

    pub fn xy(self: *const GlyphSz) m.vec2 {
        return .{ m.floaty(self.w), m.floaty(self.h) };
    }

    pub fn zw(self: *const GlyphSz) m.vec2 {
        return .{ m.floaty(self.x_off), m.floaty(self.y_off) };
    }
};

pub fn getGlyphSDF(
    font_info: [*c]const tt.stbtt_fontinfo,
    codepoint: c_int,
    pixels: f32,
    padding: u8,
    on_edge_val: u8,
    s: *GlyphSz,
) [*c]u8 {
    const scale: f32 = tt.stbtt_ScaleForPixelHeight(font_info, pixels);
    const glyph = tt.stbtt_FindGlyphIndex(font_info, codepoint);
    //TODO: i guess it has some internal font scale, or differnet fonts have it different
    return tt.stbtt_GetGlyphSDF(
        font_info,
        scale,
        glyph,
        padding,
        on_edge_val,
        32, //need more understanding here, but 4 per pixel seams ok, gives around 32 depth???
        &s.w,
        &s.h,
        &s.x_off,
        &s.y_off,
    );
}
pub fn getCodepointBitmap(
    font_info: [*c]const tt.stbtt_fontinfo,
    codepoint: c_int,
    pixels: f32,
    s: *GlyphSz,
) [*c]u8 {
    //TODO: more understancing of scale for fonts are needed
    const scale: f32 = tt.stbtt_ScaleForPixelHeight(font_info, pixels);
    return tt.stbtt_GetCodepointBitmap(
        font_info,
        0,
        scale,
        codepoint,
        &s.w,
        &s.h,
        &s.x_off,
        &s.y_off,
    );
}

const hash_len = std.crypto.hash.Sha1.digest_length;
const TtfHash = [hash_len]u8;

const per_glyph_res = 128;
pub const FontRendering = struct {
    content_sh1: TtfHash,
    content: []u8,
    info: tt.stbtt_fontinfo,

    pub fn init(io: std.Io, gpa: std.mem.Allocator, ttffile: []const u8) !FontRendering {
        var self: FontRendering = undefined;
        self.content = files.fileRead(io, gpa, ttffile) catch {
            return error.FaileReadFailed;
        };
        errdefer gpa.free(self.content);
        std.debug.print("+++ FD | file ({s}) readed ({d}B)\n", .{ ttffile, self.content.len });

        if (tt.stbtt_InitFont(&self.info, self.content.ptr, 0) == 0) {
            return error.FontInitFailed;
        }
        std.crypto.hash.Sha1.hash(self.content, &self.content_sh1, .{});
        return self;
    }

    pub fn deinit(self: *const FontRendering, gpa: std.mem.Allocator) void {
        gpa.free(self.content);
    }

    pub fn sampleCodepoint(
        self: *const FontRendering,
        gpa: std.mem.Allocator,
        codepnt: u8,
        sdf_sz: *GlyphSz,
    ) ![]u8 {
        var cdp_sz: GlyphSz = undefined;
        cdp_sz.w = 0;
        cdp_sz.h = 0;
        const bitmap = getCodepointBitmap(&self.info, @intCast(codepnt), per_glyph_res, sdf_sz);
        defer tt.stbtt_FreeBitmap(bitmap, null);

        const sdf = getGlyphSDF(&self.info, @intCast(codepnt), per_glyph_res, 8, 255, &cdp_sz);
        defer tt.stbtt_FreeSDF(sdf, null);
        std.debug.print("a: {d}x{d} | b: {d}x{d}\n", .{ cdp_sz.w, cdp_sz.h, sdf_sz.w, sdf_sz.h });
        // std.debug.assert(sdf_sz.w == cdp_sz.w and //
        //     sdf_sz.h == cdp_sz.h);

        sdf_sz.* = cdp_sz;

        const g = sdf_sz.gSize();
        const tex_gray = try gpa.alloc(u8, g.total);
        @memcpy(tex_gray, sdf);
        return tex_gray;
    }

    pub fn sampleSave(
        self: *const FontRendering,
        gpa: std.mem.Allocator,
        char: u8,
        gly_sz: *GlyphSz,
    ) ![]u8 {
        var hey: []u8 = undefined;
        switch (char != ' ') {
            true => {
                hey = try self.sampleCodepoint(gpa, char, gly_sz);
            },
            false => {
                hey = try gpa.alloc(u8, 16);
                gly_sz.* = GlyphSz{};
            },
        }
        return hey;
    }
};

pub const font_g = shu.xyGrid(font_atlas_w, font_atlas_h);
pub const font_atlas_w: u32 = 1024 * 2;
pub const font_atlas_h: u32 = 1024;

pub const Alphabet = struct {
    const show_first_blit: bool = false;
    const ascii_chars: []const u8 = //
        "abcdefghijklmnopqrstuvwxyz" ++ //
        "ABCDEFGHIJKLMNOPQRSTUVWXYZ" ++ //
        " _.,;:|0123456789()<>{}[]+-*?\"!";

    const CharLocMap = std.AutoHashMap(u8, u16);
    char_map: CharLocMap,
    char_sz_arr: []GlyphSz,
    char_atlas: []u8,
    char_uvd_arr: []m.vec4,
    font_hash: TtfHash,

    pub fn deinit(self: *Alphabet, gpa: std.mem.Allocator) void {
        gpa.free(self.char_sz_arr);
        gpa.free(self.char_atlas);
        gpa.free(self.char_uvd_arr);
        self.char_map.deinit();
    }

    fn naiveAtlas(self: *Alphabet, gpa: std.mem.Allocator, pix_w: u8, pix: []const []const u8) !void {
        var max_w: u8 = 0;
        var max_h: u8 = 0;
        for (self.char_sz_arr) |*sz| {
            if (sz.w > max_w) max_w = @intCast(sz.w);
            if (sz.h > max_h) max_h = @intCast(sz.h);
        }

        const nx: u32 = font_atlas_w / max_w;
        const ny: u32 = font_atlas_h / max_h;
        const nmax = nx * ny;
        std.debug.print("+++ nx:{d} ny:{d} nmax:{d}\n", .{ nx, ny, nmax });
        std.debug.assert(nmax > self.char_sz_arr.len);

        var atlas_uv_data = try gpa.alloc(m.vec4, self.char_sz_arr.len);
        errdefer gpa.free(atlas_uv_data);

        var atlas = try gpa.alloc(u8, font_atlas_w * pix_w * font_atlas_h);
        @memset(atlas, 0);
        for (0..self.char_sz_arr.len) |i| {
            const sz = self.char_sz_arr[i];
            const data = pix[i];

            const x_start = (i % nx) * max_w;
            const y_start = (i / nx) * max_h;

            atlas_uv_data[i] = m.vec4{
                m.floaty(x_start) / m.floaty(font_atlas_w),
                m.floaty(y_start) / m.floaty(font_atlas_h),
                m.floaty(sz.w) / m.floaty(font_atlas_w),
                m.floaty(sz.h) / m.floaty(font_atlas_h),
            };

            const x_off = x_start * pix_w;
            const y_off = y_start * font_atlas_w * pix_w;

            const mem_off = y_off + x_off;

            const w = m.u32cast(sz.w);
            const h = m.u32cast(sz.h);
            for (0..h) |jj| {
                const src_off = jj * w * pix_w;
                const dst_off = mem_off + jj * font_atlas_w * pix_w;

                const tex_dst = atlas[dst_off .. dst_off + w * pix_w];
                const tex_src = data[src_off .. src_off + w * pix_w];
                @memcpy(tex_dst, tex_src);
            }
        }

        self.char_atlas = atlas;
        self.char_uvd_arr = atlas_uv_data;
    }

    pub fn init(io: std.Io, gpa: std.mem.Allocator, font: *const FontRendering, path_cache: []const u8) !Alphabet {
        // TODO: would like to find out if atlas stored aleady on fs
        var self: Alphabet = undefined;
        self.font_hash = font.content_sh1;
        const hit = try self.cacheCheck(io, gpa, path_cache);
        if (hit) {
            std.debug.print("+++ SDF Alphabet cache hit\n", .{});
            return self;
        }

        var char_map: CharLocMap = .init(gpa);
        try char_map.ensureTotalCapacity(ascii_chars.len);
        errdefer char_map.deinit();

        var how_big = try gpa.alloc(GlyphSz, ascii_chars.len);
        errdefer gpa.free(how_big);

        var count: u16 = 0;
        var individual_sdf_data = try gpa.alloc([]u8, ascii_chars.len);
        defer {
            for (0..count) |i| gpa.free(individual_sdf_data[i]);
            gpa.free(individual_sdf_data);
        }

        var gly_sz: GlyphSz = undefined;
        for (ascii_chars) |char| {
            const idx: u8 = @as(u8, @intCast(count));
            try char_map.put(char, idx);
            individual_sdf_data[idx] = try font.sampleSave(gpa, char, &gly_sz);
            how_big[idx] = gly_sz;
            count += 1;
        }

        self.char_map = char_map;
        self.char_sz_arr = how_big;

        const sdf_byte_per_pix = 1;
        try self.naiveAtlas(gpa, sdf_byte_per_pix, individual_sdf_data);
        errdefer @panic("TODO: in case of cache store failed");
        try self.cacheStore(io, gpa, path_cache);

        // _ = cache_at;
        // _ = io;
        return self;
    }

    pub fn cacheStore(self: *const Alphabet, io: std.Io, gpa: std.mem.Allocator, cache_path: []const u8) !void {
        var font_cache = meagen.FontCache{
            .hash = self.font_hash[0..],
            .alphabet = ascii_chars,
            .sz_arr = undefined,
            .uv_arr = undefined,
            .tex = self.char_atlas,
        };

        var sz_store: std.ArrayList(meagen.GlyphSz) = try .initCapacity(gpa, self.char_sz_arr.len);
        defer sz_store.deinit(gpa);
        var uvd_store: std.ArrayList(meagen.UVLoc) = try .initCapacity(gpa, self.char_uvd_arr.len);
        defer uvd_store.deinit(gpa);

        for (self.char_sz_arr) |*sz|
            try sz_store.append(gpa, .{ .value = std.mem.asBytes(sz) });

        for (self.char_uvd_arr) |*uvd|
            try uvd_store.append(gpa, .{ .value = std.mem.asBytes(uvd) });

        font_cache.sz_arr = sz_store;
        font_cache.uv_arr = uvd_store;

        var cache_file = try std.Io.Dir.cwd().createFile(io, cache_path, .{});
        defer cache_file.close(io);

        var some_space: [1024]u8 = undefined;
        var writer = cache_file.writer(io, some_space[0..]);
        const iowriter = &writer.interface;
        try font_cache.encode(iowriter, gpa);
        try iowriter.flush();
        std.debug.print("+++ Font cache saved: | {s}\n", .{cache_path});
    }

    pub fn cacheCheck(self: *Alphabet, io: std.Io, gpa: std.mem.Allocator, cache_path: []const u8) !bool {
        var cache_file = std.Io.Dir.cwd().openFile(
            io,
            cache_path,
            .{ .mode = .read_only },
        ) catch |err| {
            std.debug.print("||| cache read failed but its okey | {s}\n", .{@errorName(err)});
            return false;
        };
        defer cache_file.close(io);

        var scratch_space: [1024]u8 = undefined;
        var reader = cache_file.reader(io, scratch_space[0..]);
        const ioreader = &reader.interface;
        var cache = try meagen.FontCache.decode(ioreader, gpa);
        defer cache.deinit(gpa);

        const match_a = std.mem.eql(u8, self.font_hash[0..], cache.hash);
        const match_b = std.mem.eql(u8, ascii_chars, cache.alphabet);

        const cond = match_a and match_b;
        if (!cond) {
            std.debug.print("||| cache miss\n", .{});
            return false;
        }

        const mark: []const u8 = "  <+> ";
        std.debug.print("{s} cache hit {s}\n", .{ mark, mark });

        self.char_map = .init(gpa);
        try self.char_map.ensureTotalCapacity(ascii_chars.len);
        errdefer self.char_map.deinit();
        for (0.., ascii_chars) |i, char| try self.char_map.put(char, m.u16cast(i));

        self.char_sz_arr = try gpa.alloc(GlyphSz, ascii_chars.len);
        errdefer gpa.free(self.char_sz_arr);
        for (0.., cache.sz_arr.items) |i, item| {
            self.char_sz_arr[i] = std.mem.bytesToValue(GlyphSz, item.value);
        }

        self.char_uvd_arr = try gpa.alloc(m.vec4, ascii_chars.len);
        errdefer gpa.free(self.char_uvd_arr);
        for (0.., cache.uv_arr.items) |i, item| {
            self.char_uvd_arr[i] = std.mem.bytesToValue(m.vec4, item.value);
        }

        self.char_atlas = try gpa.dupe(u8, cache.tex);

        var content_hash: [hash_len]u8 = undefined;
        std.crypto.hash.Sha1.hash(self.char_atlas, &content_hash, .{});

        // std.debug.print("load", args: anytype)

        return true;
    }

    const Corner = enum(u8) {
        upleft = 0,
        upright,
        downright,
        downleft,
    };

    const TextInfo = struct {
        sz: TextSz,
        corner: Corner,
    };

    fn downRightScaler(screan: m.vec2, blit: BlitMetrics) m.vec2 {
        return m.vec2{ screan[0] - blit.w, -screan[1] + blit.h };
    }

    const types = @import("types.zig");
    pub fn BlitText(
        self: *const Alphabet,
        instances: [*]sht.PerInstance,
        inst_group: *types.InstGroup,
        info: TextInfo,
        text: []const u8,
        screan: m.vec2,
    ) !BlitMetrics {
        const lim_num = 2048;
        std.debug.assert(text.len < lim_num);

        const stack_size = lim_num * @sizeOf(sht.PerInstance);
        var stack_mem: [stack_size]u8 = undefined;
        var provider: std.heap.FixedBufferAllocator = .init(&stack_mem);
        const fba = provider.allocator();
        const scratchpad: []sht.PerInstance = try fba.alloc(sht.PerInstance, text.len);

        const blit = try self.blitInstances(
            scratchpad,
            info.sz,
            text,
        );
        // TODO: shift to corners
        const corner_offset = switch (info.corner) {
            .upleft => m.zero(2),
            .upright => m.vec2{ screan[0] - blit.w, 0 },
            .downleft => m.vec2{ 0, -screan[1] + blit.h },
            .downright => m.vec2{ screan[0] - blit.w, -screan[1] + blit.h },
        };

        for (scratchpad[0..blit.n]) |*inst| {
            const char_pose: m.vec2 = inst.offset_2d;
            inst.offset_2d = char_pose + corner_offset;
        }

        @memcpy(instances + inst_group.base, scratchpad[0..blit.n]);
        inst_group.num = blit.n;

        return blit;
    }

    fn blitInstances(
        self: *const Alphabet,
        dst: []sht.PerInstance,
        text_sz: TextSz,
        text: []const u8,
    ) !BlitMetrics {
        var metrics: BlitMetrics = .{};

        var inst_num: u16 = 0;
        var cursor_glyph: u16 = 0;
        var cursor_line: u8 = 0;

        var inEscMode: bool = false;
        defer std.debug.assert(!inEscMode);

        for (text) |letter| {
            if (inEscMode) {
                if (letter == 'm') inEscMode = false;
                continue;
            }

            if (letter == '\x1b') {
                inEscMode = true;
                continue;
            }

            if (letter == '\n') {
                const line_w = cursor_glyph * text_sz.char_w;
                if (line_w > metrics.w) {
                    metrics.w = line_w;
                }

                cursor_line += 1;
                cursor_glyph = 0;
                continue;
            }

            const tid = self.char_map.get(letter) orelse {
                std.debug.print("!!! Aplhabet is missing: {d} ascii char\n", .{letter});
                return error.charMissing;
            };
            const gly_sz = self.char_sz_arr[tid];
            if (gly_sz.empty()) { //skips " " spaces
                cursor_glyph += 1;
                continue;
            }

            const l_xpos: f32 = m.floaty(cursor_glyph) * text_sz.char_w;
            const l_ypos: f32 = m.floaty(cursor_line) * text_sz.line_h;

            const wh = gly_sz.xy() / m.splat2d(per_glyph_res);
            const xoyo = gly_sz.zw() / m.splat2d(per_glyph_res);

            const val = sht.PerInstance{
                .offset_2d = .{ l_xpos, -l_ypos }, //screan placement
                .offset_4d = .{ wh[0], wh[1], xoyo[0], -xoyo[1] },
                .new_usage = self.char_uvd_arr[tid],
                .other_offsets = .{ text_sz.char_w, 0 },
            };
            dst[inst_num] = val;
            inst_num += 1;
            cursor_glyph += 1;
        }
        {
            const line_w = cursor_glyph * text_sz.char_w;
            if (line_w > metrics.w) {
                metrics.w = line_w;
            }
            metrics.h = text_sz.line_h * cursor_line;
            metrics.n = inst_num;
        }
        return metrics;
    }
};

pub const BlitMetrics = struct {
    w: f32 = 0,
    h: f32 = 0,
    n: u16 = 0,
};

pub const TextSz = struct {
    char_w: f32 = 32,
    line_h: f32 = 42,

    pub fn scaled(base: TextSz, scale: f32) TextSz {
        return TextSz{
            .char_w = base.char_w * scale,
            .line_h = base.line_h * scale,
        };
    }
};

pub const TextBlitter = struct {
    abc: *const Alphabet,
    state_ref: *frame.FrameState,
    text_sz: TextSz,

    pub fn init(
        abc: *const Alphabet,
        state_ref: *frame.FrameState,
        text_sz: TextSz,
    ) TextBlitter {
        return .{
            .state_ref = state_ref,
            .abc = abc,
            .text_sz = text_sz,
        };
    }

    pub fn contentBlit(
        self: *const TextBlitter,
        instances: [*]sht.PerInstance,
        screen: m.vec2,
        content: []const u8,
    ) !void {
        var blit_group = self.state_ref.char_group;
        const main_info = try self.abc.BlitText(
            instances,
            &blit_group,
            .{
                .corner = .upleft,
                .sz = self.text_sz.scaled(0.6),
            },
            content,
            screen,
        );

        blit_group.base += main_info.n;
        const side_blit = try self.abc.BlitText(
            instances,
            &blit_group,
            .{
                .corner = .downleft,
                .sz = self.text_sz.scaled(0.4),
            },
            "+ w|s|a|d - to move\n+ space - to pan\n",
            screen,
        );

        self.state_ref.char_group.num = main_info.n + side_blit.n;
    }
};
