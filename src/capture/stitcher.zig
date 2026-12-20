//
// stitcher.zig
//
// Bidirectional scrolling long-screenshot stitcher using 8-strip SIMD row hashing.
//

const std = @import("std");
const Pages = @import("pages.zig").Pages;
const pixel = @import("../graphics/pixel.zig");

pub const STRIP_COUNT = 8;
pub const MAX_CANVAS_ROWS = 32000;
pub const MAX_CANVAS_PIXELS = 40_000_000;

const HashSlot = struct {
    key: u32 = 0,
    strip: u8 = 0,
    // Canvas coordinates stay within +/- 32000. Four matches are already common.
    count: u16 = 0,
    rows: [3]i16 = .{ 0, 0, 0 },
};

// Incremental row-matching stitcher for scrolling captures.
pub const Stitcher = struct {
    allocator: std.mem.Allocator,
    width: usize,
    height: usize,
    max_rows: usize,
    strip_width: usize,
    pages: Pages,
    canvas: []u32,
    canvas_hashes: []u32,
    scratch: []u32,
    frame_hashes: []u32,
    prev_hashes: []u32,
    previous_pixels: []u32,
    side_fill: []u32,
    fixed_left: usize = 0,
    fixed_right: usize = 0,
    table: []HashSlot,
    votes: []u32,
    origin_row: i32,
    top_row: i32 = 0,
    bottom_row: i32 = 0,
    last_pos: i32 = 0,
    // A newly exposed band may still be waiting for its first paint.
    pending_rows: i32 = 0,
    edge_step: i32 = 0,
    paint_revision: u8 = 0,
    started: bool = false,
    lost: bool = false,
    partial: bool = false,
    full: bool = false,

    // Allocate stitcher buffers for frames of (width x height) pixels.
    pub fn init(allocator: std.mem.Allocator, width: usize, height: usize) !Stitcher {
        if (width < 16 or height < 16) return error.FrameTooSmall;

        const cap_rows = @min(MAX_CANVAS_ROWS, MAX_CANVAS_PIXELS / width);
        if (height > cap_rows) return error.FrameTooLarge;

        var table_size: usize = 1024;
        while (table_size < height * STRIP_COUNT * 6) table_size *= 2;

        const pages = try Pages.init(width, STRIP_COUNT, height, cap_rows);
        errdefer pages.deinit();
        const table = try allocator.alloc(HashSlot, table_size);
        errdefer allocator.free(table);
        // Two alternating frames and a histogram share a fixed-size buffer.
        const count = height * STRIP_COUNT;
        const scratch = try allocator.alloc(u32, count * 2 + height * 2 + 1);
        errdefer allocator.free(scratch);
        const previous_pixels = try allocator.alloc(u32, width * height);
        errdefer allocator.free(previous_pixels);
        const side_fill = try allocator.alloc(u32, width);

        return .{
            .allocator = allocator,
            .width = width,
            .height = height,
            .max_rows = pages.offset + height,
            .strip_width = (width + STRIP_COUNT - 1) / STRIP_COUNT,
            .pages = pages,
            .canvas = pages.pixels[pages.offset * width ..][0 .. height * width],
            .canvas_hashes = pages.hashes[pages.offset * STRIP_COUNT ..][0..count],
            .scratch = scratch,
            .frame_hashes = scratch[0..count],
            .prev_hashes = scratch[count..][0..count],
            .votes = scratch[count * 2 ..],
            .previous_pixels = previous_pixels,
            .side_fill = side_fill,
            .table = table,
            .origin_row = 0,
        };
    }

    // Release all stitcher buffers.
    pub fn deinit(self: *Stitcher) void {
        self.pages.deinit();
        self.allocator.free(self.scratch);
        self.allocator.free(self.table);
        self.allocator.free(self.previous_pixels);
        self.allocator.free(self.side_fill);
    }

    // The editor displays the active slice but owns its entire mapping.
    pub fn take_canvas(self: *Stitcher) []u32 {
        defer self.pages.pixels = &.{};
        return self.pages.pixels;
    }

    // Return total stitched height in rows so far.
    pub fn total_rows(self: *const Stitcher) usize {
        if (!self.started) return 0;
        return @intCast(self.bottom_row - self.top_row);
    }

    // Return a slice pointing to the stitched canvas rows [top_row..bottom_row).
    pub fn result_pixels(self: *const Stitcher) []const u32 {
        if (!self.started) return &.{};
        const start_row: usize = @intCast(self.origin_row + self.top_row);
        const rows = self.total_rows();
        return self.canvas[start_row * self.width .. (start_row + rows) * self.width];
    }

    // Hash all strips of a captured frame using the active CPU ASM hash kernel.
    fn hash_frame(self: *Stitcher, frame: [*]const u32, stride_pixels: usize) void {
        for (0..self.height) |y| {
            const row = frame + y * stride_pixels;
            const out = self.frame_hashes[y * STRIP_COUNT ..];
            for (0..STRIP_COUNT) |s| {
                const x = s * (self.width - self.strip_width) / (STRIP_COUNT - 1);
                out[s] = pixel.row_hash_strip(row + x, self.strip_width);
            }
        }
    }

    fn store_rows(self: *Stitcher, frame: [*]const u32, stride: usize, pos: i32, start: usize, end: usize) void {
        const first: usize = @intCast(self.origin_row + pos + @as(i32, @intCast(start)));
        const dest = self.canvas[first * self.width ..];
        for (start..end, 0..) |src, dst| {
            const target = dest[dst * self.width ..][0..self.width];
            const logical = pos + @as(i32, @intCast(src));
            const raw = frame[src * stride ..][0..self.width];
            // Keep the original sidebar once. Newly exposed rows get only its
            // stationary background, never repeated navigation text or icons.
            const right = self.width - self.fixed_right;
            @memcpy(target[self.fixed_left..right], raw[self.fixed_left..right]);
            if (logical < 0 or logical >= @as(i32, @intCast(self.height))) {
                @memcpy(target[0..self.fixed_left], self.side_fill[0..self.fixed_left]);
                @memcpy(target[right..], self.side_fill[right..]);
            }
        }
        const hashes = self.frame_hashes[start * STRIP_COUNT .. end * STRIP_COUNT];
        @memcpy(self.canvas_hashes[first * STRIP_COUNT ..][0..hashes.len], hashes);
    }

    fn remember_frame(self: *Stitcher, frame: [*]const u32, stride: usize) void {
        for (0..self.height) |y| {
            @memcpy(self.previous_pixels[y * self.width ..][0..self.width], frame[y * stride ..][0..self.width]);
        }
        std.mem.swap([]u32, &self.prev_hashes, &self.frame_hashes);
    }

    // Identify stationary edge columns using actual pixels, not a whole-row
    // comparison. Blank margins alone are not evidence of a sidebar.
    fn sidebar_width(self: *const Stitcher, frame: [*]const u32, stride: usize, delta: i32, right: bool) usize {
        const h: i32 = @intCast(self.height);
        const lo = @max(@divTrunc(h, 5), -delta);
        const hi = @min(h - @divTrunc(h, 5), h - delta);
        if (hi - lo < 12) return 0;
        const sample_count: usize = @intCast(hi - lo);
        const limit = self.width * 2 / 5;
        var evidence: usize = 0;
        var extent: usize = 0;
        for (0..limit) |i| {
            const x = if (right) self.width - i - 1 else i;
            var changed: usize = 0;
            var stationary: usize = 0;
            var y = lo;
            while (y < hi) : (y += 1) {
                const at: usize = @intCast(y);
                const shifted: usize = @intCast(y + delta);
                const now = frame[at * stride + x];
                const old = self.previous_pixels[at * self.width + x];
                if (now != old) {
                    changed += 1;
                } else if (old != self.previous_pixels[shifted * self.width + x]) {
                    stationary += 1;
                }
            }
            if (changed * 100 > sample_count * 2) break;
            if (stationary >= 3) {
                evidence += 1;
                extent = i + 1;
            }
        }
        // Do not suppress an ordinary blank border, or a single thin rule.
        return if (evidence >= 8 and extent >= 12) extent else 0;
    }

    fn detect_sidebars(self: *Stitcher, frame: [*]const u32, stride: usize, left: usize, right: usize) void {
        if (self.fixed_left != 0 or self.fixed_right != 0) return;
        if (left + right == 0) return;
        self.fixed_left = left;
        self.fixed_right = right;
        // Use each column's most frequent sampled color, rather than stretching
        // a row which might contain text from the navigation panel.
        for (0..self.width) |x| {
            if (x >= left and x < self.width - right) continue;
            var samples: [24]u32 = undefined;
            for (&samples, 0..) |*v, i| v.* = frame[(self.height * (i + 1) / (samples.len + 1)) * stride + x];
            var best: usize = 0;
            var color = samples[0];
            for (samples) |v| {
                var count: usize = 0;
                for (samples) |other| count += @intFromBool(v == other);
                if (count > best) {
                    best = count;
                    color = v;
                }
            }
            self.side_fill[x] = color;
        }
        // A sidebar may become recognisable only after a larger scroll.
        var row = self.top_row;
        while (row < self.bottom_row) : (row += 1) {
            if (row >= 0 and row < @as(i32, @intCast(self.height))) continue;
            const at = @as(usize, @intCast(self.origin_row + row)) * self.width;
            const target = self.canvas[at..][0..self.width];
            @memcpy(target[0..left], self.side_fill[0..left]);
            @memcpy(target[self.width - right ..], self.side_fill[self.width - right ..]);
        }
    }

    fn sidebar_moved(self: *const Stitcher, frame: [*]const u32, stride: usize, delta: i32) bool {
        if (self.fixed_left + self.fixed_right == 0) return false;
        const h: i32 = @intCast(self.height);
        const lo = @max(@divTrunc(h, 5), -delta);
        const hi = @min(h - @divTrunc(h, 5), h - delta);
        if (hi <= lo) return false;
        var changed: usize = 0;
        var moved: usize = 0;
        var y = lo;
        while (y < hi) : (y += 2) {
            const line: usize = @intCast(y);
            const shifted: usize = @intCast(y + delta);
            for (0..self.fixed_left + self.fixed_right) |i| {
                const x = if (i < self.fixed_left) i else self.width - self.fixed_right + i - self.fixed_left;
                const now = frame[line * stride + x];
                const old = self.previous_pixels[line * self.width + x];
                if (now == old) continue;
                changed += 1;
                moved += @intFromBool(now == self.previous_pixels[shifted * self.width + x]);
            }
        }
        // If the page layout changed, do not silently paint over newly
        // scrolling content in a formerly stationary sidebar.
        const tested = @as(usize, @intCast(@divTrunc(hi - lo + 1, 2))) * (self.fixed_left + self.fixed_right);
        return changed * 5 > tested or (changed >= 16 and moved * 2 > changed);
    }

    // Fixed headers/footers may be floating panels spanning only part of the
    // selection. Look for independently stationary strips with real texture,
    // allowing short changes due to a caret, scrollbar or hover indicator.
    fn fixed_rows(self: *const Stitcher, bottom: bool, limit: usize, delta: i32, left: usize, right: usize) usize {
        var exact: usize = 0;
        while (exact < limit) : (exact += 1) {
            const row = if (bottom) self.height - 1 - exact else exact;
            const off = row * STRIP_COUNT;
            if (!std.mem.eql(u32, self.frame_hashes[off..][0..STRIP_COUNT], self.prev_hashes[off..][0..STRIP_COUNT])) break;
        }
        const cap = @min(limit, self.height * 2 / 5);
        const h: i32 = @intCast(self.height);
        var edges: [STRIP_COUNT]usize = @splat(0);
        var starts: [STRIP_COUNT]usize = @splat(0);
        for (0..STRIP_COUNT) |strip| {
            const x = strip * (self.width - self.strip_width) / (STRIP_COUNT - 1);
            if (x < left or x + self.strip_width > self.width - right) continue;
            var bad: usize = 0;
            var evidence: usize = 0;
            var stationary_rows: usize = 0;
            var last_evidence: usize = 0;
            var run_start: usize = 0;
            for (0..cap) |i| {
                const row = if (bottom) self.height - 1 - i else i;
                const off = row * STRIP_COUNT + strip;
                const now = self.frame_hashes[off];
                const old = self.prev_hashes[off];
                if (now != old) {
                    bad += 1;
                    if (bad > 4) {
                        // A floating panel need not touch the viewport edge.
                        // Only search past a narrow moving margin, never
                        // classify arbitrary stationary blocks in the body.
                        if (evidence >= 4 or (evidence >= 2 and stationary_rows >= 8) or i >= self.height / 8) break;
                        evidence = 0;
                        stationary_rows = 0;
                        last_evidence = 0;
                        run_start = i + 1;
                    }
                    continue;
                }
                bad = 0;
                const y: i32 = @intCast(row);
                const shifted = if (y + delta >= 0 and y + delta < h) y + delta else y - delta;
                if (shifted >= 0 and shifted < h and
                    old != self.prev_hashes[@as(usize, @intCast(shifted)) * STRIP_COUNT + strip])
                {
                    stationary_rows += 1;
                    // Vertical texture prevents uniform background from
                    // masquerading as a stationary banner.
                    const neighbor = if (row == 0) row + 1 else row - 1;
                    if (old != self.prev_hashes[neighbor * STRIP_COUNT + strip]) {
                        evidence += 1;
                        last_evidence = i + 1;
                    }
                }
            }
            if ((evidence >= 4 or (evidence >= 2 and stationary_rows >= 8)) and last_evidence >= run_start + 6) {
                edges[strip] = last_evidence;
                starts[strip] = run_start;
            }
        }
        var robust: usize = 0;
        for (0..STRIP_COUNT - 1) |i| {
            // Two independent neighboring strips must corroborate the panel.
            const common_end = @min(edges[i], edges[i + 1]);
            const common_start = @max(starts[i], starts[i + 1]);
            if (common_end >= common_start + 6)
                robust = @max(robust, common_end);
        }
        return @max(exact, robust);
    }

    // Choose a seam INSIDE the common moving viewport, not at its outer
    // edge. A floating control near the bottom can be flat, translucent,
    // animated, or broken into separate buttons; any of those can defeat
    // fixed-edge detection. Replacing the trailing overlap lets the next
    // frame reveal the body under the previous overlay.
    fn overlap_seam(self: *const Stitcher, delta: i32, top: usize, bottom: usize, left: usize, right: usize) ?usize {
        const step = @abs(delta);
        const lo = top + if (delta < 0) step else @as(usize, 0);
        const hi = self.height - bottom - if (delta > 0) step else @as(usize, 0);
        if (hi <= lo + 4) return null;
        const middle = lo + (hi - lo) / 2;
        const radius = @min(@as(usize, 12), (hi - lo) / 4);
        // Find a seam whose neighborhood agrees with the displaced raw
        // viewport. Static sidebars do not count as evidence.
        const search = (hi - lo) / 4;
        for (0..search + 1) |distance| {
            for (0..2) |direction| {
                if (distance == 0 and direction == 1) continue;
                const seam = if (direction == 0) middle - distance else middle + distance;
                if (seam < lo + radius or seam + radius >= hi) continue;
                var same: usize = 0;
                var total: usize = 0;
                for (seam - radius..seam + radius + 1) |y| {
                    const shifted: usize = @intCast(@as(i32, @intCast(y)) + delta);
                    const now = self.frame_hashes[y * STRIP_COUNT ..][0..STRIP_COUNT];
                    const old = self.prev_hashes[shifted * STRIP_COUNT ..][0..STRIP_COUNT];
                    for (0..STRIP_COUNT) |strip| {
                        const x = strip * (self.width - self.strip_width) / (STRIP_COUNT - 1);
                        if (x < left or x + self.strip_width > self.width - right) continue;
                        total += 1;
                        same += @intFromBool(now[strip] == old[strip]);
                    }
                }
                if (total != 0 and same * 100 >= total * 80) return seam;
            }
        }
        return null;
    }

    // Extend either end without moving or copying the existing image.
    fn reserve_rows(self: *Stitcher, top: i32, bottom: i32) !void {
        const rows: usize = @intCast(bottom - top);
        if (rows > self.max_rows) return error.CanvasFull;

        const start = self.pages.offset - @abs(top);
        const first = if (top < self.top_row) start else self.pages.offset + @as(usize, @intCast(self.bottom_row));
        if (!self.pages.extend(self.width, STRIP_COUNT, first, rows - self.total_rows())) return error.CanvasFull;

        self.canvas = self.pages.pixels[start * self.width ..][0 .. rows * self.width];
        self.canvas_hashes = self.pages.hashes[start * STRIP_COUNT ..][0 .. rows * STRIP_COUNT];
        self.origin_row = -top;
    }

    fn dominant_color(row: []const u32, color: u32) bool {
        var count: usize = 0;
        for (row) |v| count += @intFromBool(v == color);
        return count >= row.len / 2;
    }

    // A browser may fill one tile before its neighbours. Check the actual
    // changed span so a partial paint can fill a flat patch but not erase ink.
    fn flat_patch(before: []const u32, after: []const u32, background: u32, solid: bool, edge_fill: bool) bool {
        var left: usize = 0;
        var right = before.len;
        while (left < right and before[left] == after[left]) left += 1;
        if (left == right) return false;
        while (before[right - 1] == after[right - 1]) right -= 1;
        const color = before[left];
        // Treat the surrounding pixels as the local background. A page
        // may have a border or side panel of an entirely different color.
        const outer = left == 0 or right == before.len;
        if (std.mem.allEqual(u32, after[left..right], after[left])) {
            if (!outer and before[left - 1] != color and before[right] != color) return false;
            // Only a flat band can change its whole background. Keep small
            // independent lines and blocks from being cleared by a blank tile.
            if (left == 0 and right == before.len) return solid and after[0] == background;
            if (std.mem.allEqual(u32, after, after[left])) {
                if (outer and !edge_fill) return false;
                if (!std.mem.allEqual(u32, before[left..right], color)) return false;
            }
            if (!outer and !solid and color != before[0] and color != before[before.len - 1] and
                !dominant_color(before, color)) return false;
        }
        // Two late tiles can have already painted text between them.
        for (before[left..right], after[left..right]) |a, b| {
            if (a != b and a != color) return false;
        }
        return true;
    }

    // A desktop read may straddle two paints. A single transition
    // between their exact pixels is not a stationary header or footer.
    fn split_row(raw: []const u32, old: []const u32, moved: []const u32) bool {
        var last: u32 = 0;
        var runs: u32 = 0;
        for (raw, old, moved) |v, a, b| {
            if (v == a and a == b) continue;
            const side: u32 = if (v == a) 1 else if (v == b) 2 else return false;
            if (side != last) {
                runs += 1;
                last = side;
                if (runs > 2) return false;
            }
        }
        return runs == 2;
    }

    // Check both paint directions. A stationary header or footer may also
    // contain matching icons, so confirm the motion on adjacent rows.
    fn mixed_edge(self: *const Stitcher, frame: [*]const u32, stride: usize, fixed: usize, bottom: bool, delta: i32) bool {
        if (fixed < 4) return false;
        const n = 3;
        const h: i32 = @intCast(self.height);
        const y: i32 = @intCast(if (bottom) self.height - fixed - 1 else fixed);
        const first = if (bottom) y - n else y + 1;
        const prior = first + delta;
        if (y + delta < 0 or y + delta >= h or @min(first, prior) < 0 or @max(first, prior) + n > h) return false;
        const a = self.frame_hashes[@as(usize, @intCast(first)) * STRIP_COUNT ..][0 .. n * STRIP_COUNT];
        const b = self.prev_hashes[@as(usize, @intCast(prior)) * STRIP_COUNT ..][0 .. n * STRIP_COUNT];
        if (!std.mem.eql(u32, a, b) or std.mem.allEqual(u32, b, b[0])) return false;

        const row = self.origin_row + self.last_pos + y;
        const old = @as(usize, @intCast(row)) * self.width;
        const moved = @as(usize, @intCast(row + delta)) * self.width;
        const raw = frame[@as(usize, @intCast(y)) * stride ..][0..self.width];
        return split_row(raw, self.canvas[old..][0..self.width], self.canvas[moved..][0..self.width]);
    }

    // A matched scroll gives us an offset. At rest, first prove that the
    // overlap outside the new band has not moved since the last capture.
    fn repair_edge(self: *Stitcher, frame: [*]const u32, stride: usize, pos: i32, top: usize, bottom: usize) bool {
        const h: i32 = @intCast(self.height);
        const count = self.pending_rows;
        if (count == 0) return false;
        const first = @max(pos, self.top_row) + @as(i32, @intCast(top));
        const last = @min(pos + h, self.bottom_row) - @as(i32, @intCast(bottom));
        const start = if (count > 0) @max(first, self.bottom_row - count) else first;
        const end = if (count < 0) @min(last, self.top_row - count) else last;
        if (end <= start) return false;
        if (pos == self.last_pos) {
            const anchor = if (count > 0) pos else end;
            const stable = if (count > 0) start - pos else pos + h - end;
            if (stable < 4) return false;
            const len = @as(usize, @intCast(stable)) * STRIP_COUNT;
            const offset = @as(usize, @intCast(anchor - pos)) * STRIP_COUNT;
            const saved = @as(usize, @intCast(anchor + self.origin_row)) * STRIP_COUNT;
            const overlap = self.frame_hashes[offset..][0..len];
            for (overlap, self.prev_hashes[offset..][0..len], self.canvas_hashes[saved..][0..len]) |now, prev, canvas| {
                if (now != prev and now != canvas) return false;
            }

            // A desktop read can straddle a repaint. If the apparently
            // stationary end now completes the same motion, replace the
            // split row and the stale tail without counting a second scroll.
            const step = self.edge_step;
            const from = if (step > 0) start + step - pos else 0;
            const to = if (step > 0) h else end + step - pos;
            if (step != 0 and from < to) {
                var matches: usize = 0;
                var line = from;
                while (line < to) : (line += 1) {
                    const a = @as(usize, @intCast(line)) * STRIP_COUNT;
                    const shifted = @as(usize, @intCast(line - step)) * STRIP_COUNT;
                    const old = self.prev_hashes[a..][0..STRIP_COUNT];
                    if (!std.mem.eql(u32, old, self.frame_hashes[shifted..][0..STRIP_COUNT]) or
                        std.mem.eql(u32, old, self.frame_hashes[a..][0..STRIP_COUNT]) or
                        std.mem.allEqual(u32, old[1 .. STRIP_COUNT - 1], old[1])) continue;
                    matches += 1;
                    if (matches < 4) continue;
                    const lo: usize = if (step > 0) @intCast(from - 1) else 0;
                    const hi: usize = if (step > 0) self.height else @intCast(to + 1);
                    self.store_rows(frame, stride, pos, lo, hi);
                    self.paint_revision +%= 1;
                    return true;
                }
            }
        }

        const background = frame[(self.height / 2) * stride + self.width / 2];
        var changed = false;
        var solid_end = start;
        var edge_end = start;
        var row = start;
        while (row < end) : (row += 1) {
            const y: usize = @intCast(row - pos);
            const prev = @as(usize, @intCast(row + self.origin_row)) * STRIP_COUNT;
            const before = self.canvas_hashes[prev..][0..STRIP_COUNT];
            const after = self.frame_hashes[y * STRIP_COUNT ..][0..STRIP_COUNT];
            if (std.mem.eql(u32, before, after)) continue;
            const offset = @as(usize, @intCast(row + self.origin_row)) * self.width;
            // Only a band, not a thin rule, may change to a solid background.
            if (row >= solid_end and std.mem.allEqual(u32, before, before[0])) {
                var to = row + 1;
                while (to < end) : (to += 1) {
                    const at = prev + @as(usize, @intCast(to - row)) * STRIP_COUNT;
                    if (!std.mem.eql(u32, before, self.canvas_hashes[at..][0..STRIP_COUNT])) break;
                }
                if (to - row >= 4) solid_end = to;
            }
            const pixels = self.canvas[offset..][0..self.width];
            const incoming = frame[y * stride ..][0..self.width];
            if (row >= edge_end and (pixels[0] != incoming[0] or pixels[self.width - 1] != incoming[self.width - 1])) {
                const edge = if (pixels[0] != incoming[0]) @as(usize, 0) else self.width - 1;
                var to = row + 1;
                while (to < end and self.canvas[offset + @as(usize, @intCast(to - row)) * self.width + edge] == pixels[edge]) to += 1;
                if (to - row >= 4) edge_end = to;
            }
            if (flat_patch(pixels, incoming, background, row < solid_end, row < edge_end)) {
                self.store_rows(frame, stride, pos, y, y + 1);
                changed = true;
            }
        }
        if (changed) self.paint_revision +%= 1;
        return changed;
    }

    fn hash_slot(self: *const Stitcher, strip: usize, key: u32) *HashSlot {
        const mask = self.table.len - 1;
        var i = (@as(usize, key) ^ (strip *% 0x9E3779B9)) & mask;
        while (self.table[i].count != 0 and (self.table[i].key != key or self.table[i].strip != strip)) i = (i + 1) & mask;
        return &self.table[i];
    }

    // Feed a new captured frame into the stitcher; returns true if matched and merged.
    pub fn feed_frame(self: *Stitcher, frame: [*]const u32, stride_pixels: usize) bool {
        if (self.full or stride_pixels < self.width) return false;
        self.partial = false;
        self.hash_frame(frame, stride_pixels);

        if (!self.started) {
            self.store_rows(frame, stride_pixels, 0, 0, self.height);
            self.top_row = 0;
            self.bottom_row = @intCast(self.height);
            self.last_pos = 0;
            self.started = true;
            self.remember_frame(frame, stride_pixels);
            return true;
        }

        // Skip duplicate frames where almost every strip hash is unchanged.
        var unchanged: usize = 0;
        const total_strips = self.height * STRIP_COUNT;
        for (0..total_strips) |i| {
            if (self.frame_hashes[i] == self.prev_hashes[i]) unchanged += 1;
        }
        if (unchanged < total_strips and self.repair_edge(frame, stride_pixels, self.last_pos, 0, 0)) {
            self.lost = false;
            self.remember_frame(frame, stride_pixels);
            return true;
        }
        if (unchanged * 100 >= total_strips * 98) {
            self.lost = false;
            return false;
        }

        // Match against the last accepted raw viewport. Stitched output
        // contains fixed overlays and is not a reliable motion reference.
        @memset(self.table, .{});
        const h_i32: i32 = @intCast(self.height);
        for (0..self.height) |y| {
            const row_h = self.prev_hashes[y * STRIP_COUNT ..];
            for (0..STRIP_COUNT) |strip| {
                const key = row_h[strip];
                const slot = self.hash_slot(strip, key);
                slot.key = key;
                slot.strip = @intCast(strip);
                if (slot.count < slot.rows.len) slot.rows[slot.count] = @intCast(y);
                slot.count +|= 1;
            }
        }

        // Cast offset votes for rare hashes that moved relative to previous frame.
        @memset(self.votes, 0);
        for (0..self.height) |y| {
            const fy_hashes = self.frame_hashes[y * STRIP_COUNT ..];
            const py_hashes = self.prev_hashes[y * STRIP_COUNT ..];
            for (0..STRIP_COUNT) |s| {
                const key = fy_hashes[s];
                if (key == py_hashes[s]) continue; // Ignore static headers/sidebars.
                const slot = self.hash_slot(s, key);
                if (slot.count > slot.rows.len) continue;
                for (slot.rows[0..slot.count]) |row| {
                    const delta = @as(i32, row) - @as(i32, @intCast(y));
                    if (delta >= -h_i32 and delta <= h_i32) self.votes[@intCast(delta + h_i32)] += 1;
                }
            }
        }

        // Pick winning offset if it clearly beats the runner-up.
        var best_votes: u32 = 0;
        var second_votes: u32 = 0;
        var best_delta: i32 = 0;
        for (self.votes, 0..) |v, idx| {
            if (v > best_votes) {
                second_votes = best_votes;
                best_votes = v;
                best_delta = @as(i32, @intCast(idx)) - h_i32;
            } else if (v > second_votes) {
                second_votes = v;
            }
        }

        if (best_votes < 4 or best_votes < second_votes * 2) {
            self.lost = true;
            return false;
        }

        self.lost = false;
        const new_pos = self.last_pos + best_delta;
        if (best_delta == 0) {
            self.remember_frame(frame, stride_pixels);
            return false;
        }
        var matched_rows: usize = 0;
        var matched: usize = 0;
        var conflicting: usize = 0;
        for (0..self.height) |y| {
            const shifted = @as(i32, @intCast(y)) + best_delta;
            if (shifted < 0 or shifted >= h_i32) continue;
            const now = self.frame_hashes[y * STRIP_COUNT ..][0..STRIP_COUNT];
            const old = self.prev_hashes[y * STRIP_COUNT ..][0..STRIP_COUNT];
            const moved = self.prev_hashes[@as(usize, @intCast(shifted)) * STRIP_COUNT ..][0..STRIP_COUNT];
            var supported = false;
            for (now, old, moved) |n, o, m| {
                if (n == o) continue;
                if (n == m) {
                    matched += 1;
                    supported = true;
                } else if (o != m) conflicting += 1;
            }
            matched_rows += @intFromBool(supported);
        }
        if (matched_rows < 3 or matched * 2 < conflicting) {
            self.lost = true;
            return false;
        }

        const new_top = @min(self.top_row, new_pos);
        const new_bottom = @max(self.bottom_row, new_pos + h_i32);
        const added = (new_top - self.top_row) + (new_bottom - self.bottom_row);
        const rows = @abs(added);
        const overlap = self.height - rows;
        if (self.sidebar_moved(frame, stride_pixels, best_delta)) {
            self.lost = true;
            return false;
        }
        const discover_sides = self.fixed_left == 0 and self.fixed_right == 0;
        const left = if (discover_sides) self.sidebar_width(frame, stride_pixels, best_delta, false) else self.fixed_left;
        const right = if (discover_sides) self.sidebar_width(frame, stride_pixels, best_delta, true) else self.fixed_right;
        const top = self.fixed_rows(false, overlap, best_delta, left, right);
        const bottom = self.fixed_rows(true, overlap - top, best_delta, left, right);
        // A late strip from the previous frame can briefly seem to undo
        // the last step. It cannot establish motion without any overlap.
        if (top + bottom + @abs(best_delta) >= self.height) {
            self.lost = true;
            return false;
        }
        if (added != 0) {
            if (top + bottom >= overlap) {
                self.lost = true;
                return false;
            }
            const fixed = if (added < 0) top else bottom;
            const seam = self.overlap_seam(best_delta, top, bottom, left, right) orelse {
                self.lost = true;
                return false;
            };
            // Keep the proven edge extent as a minimum; the interior seam
            // normally replaces substantially more of the previous viewport.
            const cut = if (added < 0) @max(rows + top, seam) else @min(overlap - bottom, seam);
            self.partial = self.mixed_edge(frame, stride_pixels, fixed, added > 0, best_delta);
            if (self.partial) return false;
            const opposite = if (added < 0) bottom else top;
            const split = self.mixed_edge(frame, stride_pixels, opposite, added < 0, best_delta);
            self.reserve_rows(new_top, new_bottom) catch {
                self.full = true;
                return false;
            };
            self.detect_sidebars(frame, stride_pixels, left, right);
            const extent: i32 = @intCast(if (added < 0) cut else self.height - cut);
            const band = if (added < 0) -extent else extent;
            // The first view can itself be incomplete before the first scroll.
            const pending = self.pending_rows;
            if (pending == 0) self.pending_rows = if (added > 0) h_i32 else -h_i32;
            // Keep the one ambiguous row at the opposite edge. The rest of
            // the overlap may still contain content missing on the first pass.
            const skip_top = top + @as(usize, @intFromBool(split and added > 0));
            const skip_bottom = bottom + @as(usize, @intFromBool(split and added < 0));
            _ = self.repair_edge(frame, stride_pixels, new_pos, skip_top, skip_bottom);
            // Replace the trailing/leading half of the verified overlap.
            // Old floating controls are displaced out of the retained
            // viewport and replaced by newly revealed real document pixels.
            if (added < 0) {
                self.store_rows(frame, stride_pixels, new_pos, 0, cut);
            } else {
                self.store_rows(frame, stride_pixels, new_pos, cut, self.height);
            }

            self.pending_rows = band;
            self.edge_step = added;
            // Fast consecutive scrolls can expose adjacent blank bands.
            if (pending != 0 and (pending > 0) == (added > 0) and @abs(pending + added) + 4 <= self.height) {
                const start = if (added < 0) fixed else overlap - fixed;
                const hashes = self.frame_hashes[start * STRIP_COUNT ..][0 .. rows * STRIP_COUNT];
                if (std.mem.allEqual(u32, hashes, hashes[0])) {
                    self.pending_rows = pending + added;
                    self.edge_step = 0;
                }
            }
        } else {
            _ = self.repair_edge(frame, stride_pixels, new_pos, top, bottom);
            self.edge_step = 0;
        }
        self.top_row = new_top;
        self.bottom_row = new_bottom;
        self.last_pos = new_pos;
        self.remember_frame(frame, stride_pixels);
        return true;
    }
};
