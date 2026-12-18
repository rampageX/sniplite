// Incremental rectangular capture in physical desktop coordinates.
const types = @import("../platform/platform.zig");
const Rect = types.Rect;

// Each region remains independent. Bounds are used only for the output canvas.
pub const Selection = struct {
    pub const capacity = 128;
    active: bool = false,
    bounds: Rect = .{},
    regions: [capacity]Rect = @splat(.{}),
    count: usize = 0,

    pub fn start(self: *Selection, seed: Rect) void {
        self.* = .{ .active = true };
        self.add(seed);
    }

    pub fn add(self: *Selection, candidate: Rect) void {
        if (candidate.is_empty() or self.count == capacity) return;
        for (self.regions[0..self.count]) |r| if (r.equals(candidate)) return;
        self.regions[self.count] = candidate;
        self.count += 1;
        self.bounds = self.bounds.unite(candidate);
    }

    pub fn undo(self: *Selection) void {
        if (self.count == 0) return;
        self.count -= 1;
        self.bounds = .{};
        for (self.regions[0..self.count]) |r| self.bounds = self.bounds.unite(r);
    }

    pub fn contains(self: *const Selection, x: i32, y: i32) bool {
        for (self.regions[0..self.count]) |r| if (r.contains(x, y)) return true;
        return false;
    }

    // Cropping keeps the selected desktop pixels in place.
    pub fn clipped(self: *const Selection, box: Rect) Selection {
        var result = Selection{ .active = self.active };
        for (self.regions[0..self.count]) |r| result.add(r.intersect(box));
        return result;
    }

    pub fn translate(self: *Selection, dx: i32, dy: i32) void {
        if (self.count == 0) return;
        for (self.regions[0..self.count]) |*r| {
            r.left += dx;
            r.right += dx;
            r.top += dy;
            r.bottom += dy;
        }
        self.bounds.left += dx;
        self.bounds.right += dx;
        self.bounds.top += dy;
        self.bounds.bottom += dy;
    }

    // Clear every pixel outside the selected regions, including gaps inside
    // a single display. Sort once and merge overlapping spans per row.
    pub fn mask(self: *const Selection, pixels: []u32, box: Rect) void {
        if (box.is_empty()) return;
        const width: usize = @intCast(box.width());
        const height: usize = @intCast(box.height());
        if (pixels.len / width < height) return;
        var sorted: [capacity]Rect = undefined;
        @memcpy(sorted[0..self.count], self.regions[0..self.count]);
        for (0..self.count) |i| {
            if (i == 0) continue;
            const r = sorted[i];
            var j = i;
            while (j > 0 and sorted[j - 1].left > r.left) : (j -= 1) sorted[j] = sorted[j - 1];
            sorted[j] = r;
        }
        for (0..height) |row| {
            const y = box.top + @as(i32, @intCast(row));
            const line = pixels[row * width ..][0..width];
            var end: usize = 0;
            for (sorted[0..self.count]) |r| {
                if (y < r.top or y >= r.bottom) continue;
                const left: usize = @intCast(@max(box.left, @min(box.right, r.left)) - box.left);
                const right: usize = @intCast(@max(box.left, @min(box.right, r.right)) - box.left);
                if (left > end) @memset(line[end..left], 0);
                end = @max(end, right);
            }
            @memset(line[end..], 0);
        }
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

test "independent regions preserve gaps and undo" {
    const std = @import("std");
    var s = Selection{};
    s.start(.{ .left = 0, .top = 0, .right = 2, .bottom = 2 });
    const second = Rect{ .left = 4, .top = 1, .right = 6, .bottom = 3 };
    s.add(second);
    s.add(second);
    try std.testing.expectEqual(@as(usize, 2), s.count);
    try std.testing.expect(!s.contains(3, 1));
    var pixels: [18]u32 = @splat(1);
    s.mask(&pixels, .{ .right = 6, .bottom = 3 });
    try std.testing.expectEqualSlices(u32, &.{ 1, 1, 0, 0, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 0, 0, 1, 1 }, &pixels);
    s.undo();
    try std.testing.expectEqual(@as(usize, 1), s.count);
    try std.testing.expect(s.bounds.equals(.{ .right = 2, .bottom = 2 }));
    s.undo();
    try std.testing.expect(s.bounds.is_empty());
}

test "crop keeps independent regions in place" {
    const std = @import("std");
    var s = Selection{};
    s.start(.{ .right = 6, .bottom = 2 });
    s.add(.{ .left = 0, .top = 3, .right = 2, .bottom = 5 });
    const cropped = s.clipped(.{ .right = 4, .bottom = 5 });
    try std.testing.expect(cropped.regions[0].equals(.{ .right = 4, .bottom = 2 }));
    try std.testing.expect(cropped.regions[1].equals(.{ .top = 3, .right = 2, .bottom = 5 }));
    s.translate(10, -3);
    try std.testing.expect(s.regions[1].equals(.{ .left = 10, .top = 0, .right = 12, .bottom = 2 }));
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
