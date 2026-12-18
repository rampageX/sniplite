// Incremental rectangular capture in physical desktop coordinates.
const types = @import("../platform/platform.zig");
const Rect = types.Rect;

pub const Selection = struct {
    active: bool = false,
    bounds: Rect = .{},
    history: [64]Rect = @splat(.{}),
    count: usize = 0,

    pub fn start(self: *Selection, seed: Rect) void {
        self.* = .{ .active = true, .bounds = seed };
    }

    pub fn preview(self: *const Selection, candidate: Rect) Rect {
        return self.bounds.unite(candidate);
    }

    pub fn add(self: *Selection, candidate: Rect) void {
        if (candidate.is_empty()) return;
        const next = self.preview(candidate);
        if (next.equals(self.bounds)) return;
        if (self.count == self.history.len) {
            @memmove(self.history[0 .. self.count - 1], self.history[1..self.count]);
            self.count -= 1;
        }
        self.history[self.count] = self.bounds;
        self.count += 1;
        self.bounds = next;
    }

    pub fn undo(self: *Selection) void {
        if (self.count == 0) return;
        self.count -= 1;
        self.bounds = self.history[self.count];
    }
};

pub fn to_desktop(local: Rect, display: Rect) Rect {
    if (local.is_empty()) return .{};
    return .{
        .left = local.left + display.left,
        .top = local.top + display.top,
        .right = local.right + display.left,
        .bottom = local.bottom + display.top,
    };
}

pub fn to_local(desktop: Rect, display: Rect) Rect {
    const part = desktop.intersect(display);
    if (part.is_empty()) return .{};
    return .{
        .left = part.left - display.left,
        .top = part.top - display.top,
        .right = part.right - display.left,
        .bottom = part.bottom - display.top,
    };
}

test "incremental bounds, duplicate and undo" {
    const std = @import("std");
    var s = Selection{};
    s.start(.{ .left = -100, .top = 20, .right = -20, .bottom = 80 });
    s.add(.{ .left = 10, .top = -30, .right = 50, .bottom = 40 });
    try std.testing.expect(s.bounds.equals(.{ .left = -100, .top = -30, .right = 50, .bottom = 80 }));
    s.add(.{ .left = 10, .top = -30, .right = 50, .bottom = 40 });
    try std.testing.expectEqual(@as(usize, 1), s.count);
    s.undo();
    try std.testing.expect(s.bounds.equals(.{ .left = -100, .top = 20, .right = -20, .bottom = 80 }));
}

test "desktop coordinates clip to each display" {
    const std = @import("std");
    const screen = Rect{ .left = -1920, .top = -100, .right = 0, .bottom = 980 };
    const local = Rect{ .left = 100, .top = 40, .right = 300, .bottom = 200 };
    const global = to_desktop(local, screen);
    try std.testing.expect(to_local(global, screen).equals(local));
    try std.testing.expect(to_local(.{ .left = -20, .top = 0, .right = 40, .bottom = 20 }, screen)
        .equals(.{ .left = 1900, .top = 100, .right = 1920, .bottom = 120 }));
    try std.testing.expect(to_local(.{ .left = 10, .top = 0, .right = 40, .bottom = 20 }, screen).is_empty());
}

pub fn copy_part(dest: []u32, box: Rect, display: Rect, pixels: []const u32, stride: usize, pixel_height: usize) bool {
    const part = box.intersect(display);
    if (part.is_empty()) return true;
    const sx: usize = @intCast(part.left - display.left);
    const sy: usize = @intCast(part.top - display.top);
    const width: usize = @intCast(part.width());
    const height: usize = @intCast(part.height());
    const dx: usize = @intCast(part.left - box.left);
    const dy: usize = @intCast(part.top - box.top);
    const dest_stride: usize = @intCast(box.width());
    if (sx + width > stride or sy + height > pixel_height or
        (sy + height - 1) * stride + sx + width > pixels.len or
        (dy + height - 1) * dest_stride + dx + width > dest.len) return false;
    for (0..height) |row| {
        @memcpy(dest[(dy + row) * dest_stride + dx ..][0..width], pixels[(sy + row) * stride + sx ..][0..width]);
    }
    return true;
}

test "copy desktop parts with padded source rows" {
    const std = @import("std");
    const box = Rect{ .left = -2, .top = 0, .right = 2, .bottom = 2 };
    const screen = Rect{ .left = -3, .top = 0, .right = 0, .bottom = 2 };
    const src = [_]u32{ 1, 2, 3, 99, 4, 5, 6, 99 };
    var dest: [8]u32 = @splat(0);
    try std.testing.expect(copy_part(&dest, box, screen, &src, 4, 2));
    try std.testing.expectEqualSlices(u32, &.{ 2, 3, 0, 0, 5, 6, 0, 0 }, &dest);
    try std.testing.expect(!copy_part(&dest, box, screen, src[0..2], 4, 2));
}
