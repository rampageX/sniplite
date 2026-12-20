const std = @import("std");
const Stitcher = @import("stitcher.zig").Stitcher;

const W = 128;
const H = 96;
const SIDE = 24;
const FOOT = 20;
const HEAD = 10;
const Frame = [W * H]u32;

fn ink(x: usize, y: usize) u32 {
    // Distinct, reproducible text-like rows (not periodic).
    const value: u32 = @truncate((x + 1) *% 0x9e3779b9 ^ (y + 17) *% 0x85ebca6b);
    return 0xff000000 | (value & 0xffffff);
}

fn frame_at(pos: usize, sidebar: bool, bars: bool, dynamic: bool) Frame {
    var f: Frame = undefined;
    for (0..H) |y| {
        for (0..W) |x| {
            f[y * W + x] = if (sidebar and x < SIDE)
                (if (y % 7 < 2 and x > 2) ink(x + 300, y + 600) else 0xff242424)
            else if (bars and y < HEAD)
                ink(x + 100, y + 500)
            else if (bars and y >= H - FOOT)
                (if (dynamic and x >= 112 and y >= H - 3) ink(x + 200, y + pos + 800) else ink(x + 200, y + 700))
            else
                ink(x, y + pos);
        }
    }
    return f;
}

test "scroll down, up, backtracking and repeated frame preserve every ordinary pixel" {
    var st = try Stitcher.init(std.testing.allocator, W, H);
    defer st.deinit();
    for ([_]usize{ 20, 40, 60, 40, 0, 20, 60, 80 }) |pos| {
        const f = frame_at(pos, false, false, false);
        try std.testing.expect(st.feed_frame(&f, W));
        try std.testing.expect(!st.feed_frame(&f, W));
    }
    try std.testing.expectEqual(H + 80, st.total_rows());
    const result = st.result_pixels();
    for (0..H + 80) |y| {
        for (0..W) |x| try std.testing.expectEqual(ink(x, y), result[y * W + x]);
    }
}

test "dynamic footer does not repeat, header remains once, scrolling body is exact" {
    var st = try Stitcher.init(std.testing.allocator, W, H);
    defer st.deinit();
    for ([_]usize{ 0, 16, 32, 48 }) |pos| {
        const f = frame_at(pos, false, true, true);
        try std.testing.expect(st.feed_frame(&f, W));
    }
    try std.testing.expectEqual(H + 48, st.total_rows());
    const result = st.result_pixels();
    for (HEAD..H + 48 - FOOT) |y| {
        for (0..W) |x| try std.testing.expectEqual(ink(x, y), result[y * W + x]);
    }
    const last = frame_at(48, false, true, true);
    try std.testing.expectEqualSlices(u32, last[(H - FOOT) * W ..], result[(H + 48 - FOOT) * W ..]);
}

test "fixed sidebar is shown once, appended body remains pixel exact" {
    var st = try Stitcher.init(std.testing.allocator, W, H);
    defer st.deinit();
    for ([_]usize{ 0, 16, 32, 48 }) |pos| {
        const f = frame_at(pos, true, false, false);
        try std.testing.expect(st.feed_frame(&f, W));
    }
    try std.testing.expectEqual(H + 48, st.total_rows());
    try std.testing.expectEqual(SIDE, st.fixed_left);
    const result = st.result_pixels();
    const first = frame_at(0, true, false, false);
    for (0..H + 48) |y| {
        for (0..SIDE) |x| try std.testing.expectEqual(if (y < H) first[y * W + x] else 0xff242424, result[y * W + x]);
        for (SIDE..W) |x| try std.testing.expectEqual(ink(x, y), result[y * W + x]);
    }
}

test "unrelated frame is rejected without changing previous result" {
    var st = try Stitcher.init(std.testing.allocator, W, H);
    defer st.deinit();
    const first = frame_at(0, false, false, false);
    try std.testing.expect(st.feed_frame(&first, W));
    const other = frame_at(5000, false, false, false);
    try std.testing.expect(!st.feed_frame(&other, W));
    try std.testing.expectEqual(H, st.total_rows());
    try std.testing.expectEqualSlices(u32, &first, st.result_pixels());
}

test "floating composer above moving bottom margin is output only at final viewport" {
    var st = try Stitcher.init(std.testing.allocator, W, H);
    defer st.deinit();
    const start = H - 25;
    const end = H - 7;
    for ([_]usize{ 0, 12, 24, 36, 48 }) |pos| {
        var f = frame_at(pos, true, false, false);
        for (start..end) |y| {
            for (32..112) |x| f[y * W + x] = ink(x + 400, y + 900);
        }
        try std.testing.expect(st.feed_frame(&f, W));
    }
    try std.testing.expectEqual(H + 48, st.total_rows());
    const result = st.result_pixels();
    for (0..start + 48) |y| {
        for (SIDE..W) |x| try std.testing.expectEqual(ink(x, y), result[y * W + x]);
    }
    for (start + 48..end + 48) |y| {
        for (32..112) |x| try std.testing.expectEqual(ink(x + 400, y - 48 + 900), result[y * W + x]);
    }
}

test "fixed header and footer scroll upwards without duplicated banner" {
    var st = try Stitcher.init(std.testing.allocator, W, H);
    defer st.deinit();
    for ([_]usize{ 48, 32, 16, 0 }) |pos| {
        const f = frame_at(pos, false, true, true);
        try std.testing.expect(st.feed_frame(&f, W));
    }
    try std.testing.expectEqual(H + 48, st.total_rows());
    const result = st.result_pixels();
    for (HEAD..H + 48 - FOOT) |y| {
        for (0..W) |x| try std.testing.expectEqual(ink(x, y), result[y * W + x]);
    }
}

fn sparse_page(pos: usize) Frame {
    var f: Frame = @splat(0xff171717);
    for (0..H) |y| {
        const line = (y + pos) / 12;
        if ((y + pos) % 12 >= 3) continue;
        for (24..110) |x| {
            if ((x + line * 7) % 11 < 6 and x < 66 + line % 35)
                f[y * W + x] = 0xffdcdcdc ^ (ink(x, y + pos) & 0x00070707);
        }
    }
    return f;
}

test "sparse dark text and blank margins remain intact" {
    var st = try Stitcher.init(std.testing.allocator, W, H);
    defer st.deinit();
    for ([_]usize{ 0, 12, 29, 33, 47 }) |pos| {
        const f = sparse_page(pos);
        try std.testing.expect(st.feed_frame(&f, W));
    }
    try std.testing.expectEqual(H + 47, st.total_rows());
    try std.testing.expectEqual(@as(usize, 0), st.fixed_left);
    const result = st.result_pixels();
    const first = sparse_page(0);
    const last = sparse_page(47);
    try std.testing.expectEqualSlices(u32, &first, result[0 .. W * H]);
    try std.testing.expectEqualSlices(u32, &last, result[47 * W ..]);
}

test "layout change after sidebar detection is not silently erased" {
    var st = try Stitcher.init(std.testing.allocator, W, H);
    defer st.deinit();
    const first = frame_at(0, true, false, false);
    const second = frame_at(16, true, false, false);
    const reflow = frame_at(32, false, false, false);
    try std.testing.expect(st.feed_frame(&first, W));
    try std.testing.expect(st.feed_frame(&second, W));
    try std.testing.expect(!st.feed_frame(&reflow, W));
    try std.testing.expect(st.lost);
    try std.testing.expectEqual(H + 16, st.total_rows());
}

const CW = 320;
const CH = 208;
const ComposerFrame = [CW * CH]u32;
const composer_top = 174;
const arrow_top = 152;
const composer_left = 126;
const composer_right = 260;

fn chat_pixel(x: usize, y: usize) u32 {
    if (x < 112 or x >= 266 or y % 11 >= 4) return 0xff000000;
    const line = y / 11;
    if ((x + line * 7) % 13 < 7 and x < 180 + line % 80)
        return 0xffbbbbbb ^ (ink(x, y) & 0x003f3f3f);
    return 0xff000000;
}

fn chat_view(pos: usize) ComposerFrame {
    var f: ComposerFrame = undefined;
    for (0..CH) |y| {
        for (0..CW) |x| {
            f[y * CW + x] = if (x < 56)
                (if (x > 4 and y % 13 < 3) ink(x + 500, y + 600) else 0xff181818)
            else
                chat_pixel(x, y + pos);
            // A dark, almost flat pill with only its small label and button
            // textured; bright changing pixels outside the pill.
            if (y >= composer_top and y < composer_top + 19 and x >= composer_left and x < composer_right) {
                const dy = y - composer_top;
                const inset: usize = if (dy < 3 or dy >= 16) 4 else 0;
                if (x >= composer_left + inset and x < composer_right - inset) {
                    f[y * CW + x] = 0xff292929;
                    if (dy >= 8 and dy <= 10 and x >= 134 and x < 164 and x % 3 != 0)
                        f[y * CW + x] = 0xff999999;
                    if (dy >= 5 and dy < 14 and x >= 248 and x < 256)
                        f[y * CW + x] = 0xff00d044;
                }
            }
            // Separate small floating scroll-to-bottom button.
            if (y >= arrow_top and y < arrow_top + 9 and x >= 187 and x < 196)
                f[y * CW + x] = if (x == 191 or y == arrow_top + 4) 0xffaaaaaa else 0xff252525;
        }
    }
    return f;
}

test "sparse chat composer and detached arrow do not repeat between scrolls" {
    var st = try Stitcher.init(std.testing.allocator, CW, CH);
    defer st.deinit();
    const positions = [_]usize{ 0, 7, 21, 36, 47, 66, 83, 103, 116, 139 };
    for (positions) |pos| {
        const f = chat_view(pos);
        try std.testing.expect(st.feed_frame(&f, CW));
    }
    const last_pos = positions[positions.len - 1];
    try std.testing.expectEqual(CH + last_pos, st.total_rows());
    const output = st.result_pixels();
    for (0..last_pos + arrow_top) |y| {
        for (60..CW) |x| {
            if (chat_pixel(x, y) != output[y * CW + x]) {
                std.debug.print("chat mismatch at ({d},{d}) expected {x} actual {x}\n", .{ x, y, chat_pixel(x, y), output[y * CW + x] });
                return error.ChatGhost;
            }
        }
    }
    const last = chat_view(last_pos);
    for (arrow_top..CH) |y| {
        try std.testing.expectEqualSlices(u32, last[y * CW + 60 .. (y + 1) * CW], output[(y + last_pos) * CW + 60 .. (y + last_pos + 1) * CW]);
    }
}
