// Interaction tests use a synchronous snap provider and two virtual displays.
const std = @import("std");
const types = @import("../platform/platform.zig");
const session = @import("session.zig");
const config = @import("../core/config.zig");

const Host = struct {
    first: [8000]u32 = @splat(0xff112233),
    second: [8000]u32 = @splat(0xff445566),
    copied: bool = false,
    refine: bool = false,
    width: i32 = 0,
    height: i32 = 0,
    samples: [3]u32 = @splat(0),

    fn from(ctx: ?*anyopaque) *Host {
        return @ptrCast(@alignCast(ctx.?));
    }

    fn begin(ctx: ?*anyopaque, out: *types.DisplayList) callconv(.c) bool {
        const self = from(ctx);
        out.* = .{};
        out.count = 2;
        out.displays[0] = .{ .bounds = .{ .right = 100, .bottom = 80 }, .pixel_width = 100, .pixel_height = 80, .stride_pixels = 100, .pixels_bgra = &self.first };
        out.displays[1] = .{ .bounds = .{ .left = 110, .right = 210, .bottom = 80 }, .pixel_width = 100, .pixel_height = 80, .stride_pixels = 100, .pixels_bgra = &self.second };
        return true;
    }

    fn snap(ctx: ?*anyopaque, index: i32, p: types.Point, callback: types.SnapCallback, user: ?*anyopaque) callconv(.c) void {
        const r = if (p.x < 40) types.Rect{ .left = 10, .top = 10, .right = 30, .bottom = 30 } else types.Rect{ .left = 50, .top = 10, .right = 70, .bottom = 30 };
        if (from(ctx).refine and p.x >= 40) {
            const window = types.Rect{ .left = 45, .top = 5, .right = 90, .bottom = 45 };
            callback(index, @ptrCast(&window), 1, user);
        }
        callback(index, @ptrCast(&r), 1, user);
    }

    fn copy(ctx: ?*anyopaque, pixels: [*]const u32, w: i32, h: i32, stride: i32) callconv(.c) bool {
        const self = from(ctx);
        self.copied = true;
        self.width = w;
        self.height = h;
        self.samples = .{ pixels[0], pixels[95], pixels[@intCast(w - 1)] };
        _ = stride;
        return true;
    }

    fn platform(self: *Host) types.Platform {
        return .{ .context = self, .capture_begin = begin, .snap_query_async = snap, .clipboard_write_image = copy };
    }
};

fn pointer(s: *session.OverlaySession, index: i32, kind: types.PointerKind, x: i32, y: i32, modifiers: u32) void {
    s.on_pointer(&.{ .display_index = index, .kind = kind, .button = if (kind == .move) .none else .left, .x = x, .y = y, .modifiers = modifiers });
}

fn click(s: *session.OverlaySession, index: i32, x: i32, y: i32, modifiers: u32) void {
    pointer(s, index, .move, x, y, 0);
    pointer(s, index, .down, x, y, modifiers);
    pointer(s, index, .up, x, y, modifiers);
}

fn key(s: *session.OverlaySession, k: types.KeyCode) void {
    s.on_key(&.{ .key = k, .is_down = true });
}

test "normal selection then Ctrl-click, undo, and finish in editor" {
    var host = Host{};
    const platform = host.platform();
    var cfg = config.Config{};
    var s = session.OverlaySession.init(std.testing.allocator, &platform, &cfg);
    defer s.deinit();
    defer s.cancel();
    try std.testing.expect(s.begin(.edit));
    click(&s, 0, 15, 15, 0);
    try std.testing.expect(s.phase == .editing);
    host.refine = true;
    // Clicking without a prior move exercises the asynchronous query path.
    pointer(&s, 0, .down, 55, 15, types.MOD_CTRL);
    pointer(&s, 0, .up, 55, 15, types.MOD_CTRL);
    try std.testing.expect(s.multi_selection.active);
    try std.testing.expect(s.multi_selection.bounds.equals(.{ .left = 10, .top = 10, .right = 70, .bottom = 30 }));
    key(&s, .backspace);
    try std.testing.expect(s.multi_selection.bounds.equals(.{ .left = 10, .top = 10, .right = 30, .bottom = 30 }));
    key(&s, .enter);
    try std.testing.expect(s.phase == .editing);
    try std.testing.expect(s.selection.equals(.{ .left = 10, .top = 10, .right = 30, .bottom = 30 }));
}

test "Ctrl selection across displays copies only selected regions" {
    var host = Host{};
    const platform = host.platform();
    var cfg = config.Config{};
    var s = session.OverlaySession.init(std.testing.allocator, &platform, &cfg);
    defer s.deinit();
    defer s.cancel();
    try std.testing.expect(s.begin(.edit));
    click(&s, 0, 15, 15, types.MOD_CTRL);
    click(&s, 1, 55, 15, 0);
    try std.testing.expect(s.multi_selection.bounds.equals(.{ .left = 10, .top = 10, .right = 180, .bottom = 30 }));
    key(&s, .enter);
    try std.testing.expect(!s.is_active());
    try std.testing.expect(host.copied);
    try std.testing.expectEqual(@as(i32, 170), host.width);
    try std.testing.expectEqual(@as(i32, 20), host.height);
    try std.testing.expectEqualSlices(u32, &.{ 0xff112233, 0, 0xff445566 }, &host.samples);
}

test "independent drag leaves gaps transparent and editor cropping preserves placement" {
    var host = Host{};
    const platform = host.platform();
    var cfg = config.Config{};
    var s = session.OverlaySession.init(std.testing.allocator, &platform, &cfg);
    defer s.deinit();
    defer s.cancel();
    try std.testing.expect(s.begin(.edit));
    click(&s, 0, 15, 15, 0);
    pointer(&s, 0, .down, 55, 15, types.MOD_CTRL);
    pointer(&s, 0, .move, 75, 35, types.MOD_CTRL);
    pointer(&s, 0, .up, 75, 35, types.MOD_CTRL);
    try std.testing.expectEqual(@as(usize, 2), s.multi_selection.count);
    key(&s, .enter);
    try std.testing.expect(s.phase == .editing);
    const img = s.build_output_image() orelse return error.NoImage;
    defer std.testing.allocator.free(img.pixels);
    const w: usize = @intCast(img.width);
    try std.testing.expectEqual(@as(u32, 0xff112233), img.pixels[0]);
    try std.testing.expectEqual(@as(u32, 0), img.pixels[20]);
    try std.testing.expectEqual(@as(u32, 0xff112233), img.pixels[5 * w + 45]);
    s.selection.right = 65;
    const crop = s.build_output_image() orelse return error.NoImage;
    defer std.testing.allocator.free(crop.pixels);
    try std.testing.expectEqual(@as(i32, 55), crop.width);
    try std.testing.expectEqual(@as(u32, 0), crop.pixels[20]);
    try std.testing.expectEqual(@as(u32, 0xff112233), crop.pixels[5 * @as(usize, @intCast(crop.width)) + 45]);
}

test "multi toolbar drag saves its position and escape cancels" {
    const bar = @import("../ui/views/multi_bar.zig");
    var host = Host{};
    const platform = host.platform();
    var cfg = config.Config{};
    var s = session.OverlaySession.init(std.testing.allocator, &platform, &cfg);
    defer s.deinit();
    defer s.cancel();
    try std.testing.expect(s.begin(.edit));
    s.multi_layout = bar.Layout.compute(&s.displays.displays[0], false, &cfg, &platform, null);
    const grip = s.multi_layout.grip;
    const x = grip.left + 2;
    const y = grip.top + 2;
    pointer(&s, 0, .down, x, y, 0);
    try std.testing.expect(s.multi_grab != null);
    pointer(&s, 0, .move, x + 12, y + 20, 0);
    key(&s, .escape);
    try std.testing.expect(s.multi_grab == null);
    try std.testing.expect(cfg.multi_bar_position == null);
    pointer(&s, 0, .down, x, y, 0);
    pointer(&s, 0, .move, x + 12, y + 20, 0);
    pointer(&s, 0, .up, x + 12, y + 20, 0);
    const saved = cfg.multi_bar_position orelse return error.PositionNotSaved;
    const restored = bar.Layout.compute(&s.displays.displays[0], false, &cfg, &platform, null);
    try std.testing.expectEqual(saved.x, restored.rect.left);
    try std.testing.expectEqual(saved.y, restored.rect.top);
    try std.testing.expect(s.is_active());
}

test "multi toolbar position survives ini merge and reload" {
    const ini = @import("../core/ini.zig");
    const baseline = config.Config{};
    const cfg = config.Config{ .multi_bar_position = .{ .x = 123, .y = 456 }, .remember_tools = false };
    var buf: [16384]u8 = undefined;
    const document = try ini.merge(&cfg, &baseline, "[sniplite]\n", &buf);
    var loaded = config.Config{};
    ini.parse(&loaded, document);
    try std.testing.expect(std.meta.eql(cfg.multi_bar_position, loaded.multi_bar_position));
    try std.testing.expect(cfg.tool_settings_changed(&baseline.tools()));
}
