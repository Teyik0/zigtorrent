const std = @import("std");

pub const depth_max: usize = 64;
pub const integer_digits_max: usize = 19;
pub const dict_keys_max: u32 = 4096;

pub const NodeIndex = enum(u32) {
    null = 0,
    _,
};

pub const Span = struct {
    start: u32 = 0,
    end: u32 = 0,
};

pub const Diagnostic = struct {
    code: ParseError,
    offset: u32,
};

pub const dict_keys_limit: u32 = 65536;

pub const KeyOrder = enum { sorted, unordered };

pub const ParseOptions = struct {
    diagnostic: ?*?Diagnostic = null,
    dict_keys_max: u32 = dict_keys_max,
    key_order: KeyOrder = .sorted,
};

pub const peer_message_dict_keys_max: u32 = 128;

pub const peer_message_options: ParseOptions = .{
    .dict_keys_max = peer_message_dict_keys_max,
    .key_order = .unordered,
};

pub const Node = struct {
    key: Span,
    raw: Span,
    first_child: NodeIndex,
    next_sibling: NodeIndex,
    child_count: u32,
    data: Data,

    pub const Data = union(enum) {
        integer: i64,
        string: Span,
        list,
        dict,
    };
};

pub const Tree = struct {
    source: []const u8,
    nodes: []const Node,
    root_index: NodeIndex,
    allocated_buffer: ?[]Node = null,

    pub fn bytes(self: Tree, span: Span) ?[]const u8 {
        if (span.start > span.end or span.end > self.source.len) return null;
        return self.source[span.start..span.end];
    }

    pub fn get_node(self: Tree, index: NodeIndex) ?Node {
        if (index == .null or @backingInt(index) >= self.nodes.len) return null;
        return self.nodes[@backingInt(index)];
    }

    pub fn root(self: Tree) ?Node {
        return self.get_node(self.root_index);
    }

    pub fn get(self: Tree, dict_index: NodeIndex, key: []const u8) ?NodeIndex {
        if (dict_index == .null or @backingInt(dict_index) >= self.nodes.len) return null;
        const dict_node = self.nodes[@backingInt(dict_index)];
        if (dict_node.data != .dict) return null;

        var curr = dict_node.first_child;
        for (0..dict_node.child_count) |_| {
            if (curr == .null or @backingInt(curr) >= self.nodes.len) return null;
            const child = self.nodes[@backingInt(curr)];
            const child_key = self.bytes(child.key) orelse return null;
            if (std.mem.eql(u8, child_key, key)) return curr;
            curr = child.next_sibling;
        }
        return null;
    }

    pub fn deinit(self: Tree, allocator: std.mem.Allocator) void {
        if (self.allocated_buffer) |buf| {
            allocator.free(buf);
        }
    }
};

pub const ParseError = error{
    UnexpectedEof,
    InvalidFormat,
    LeadingZero,
    NegativeZero,
    Overflow,
    UnsortedKeys,
    DuplicateKey,
    NestingTooDeep,
    BufferTooSmall,
    TooManyKeys,
    SourceTooLarge,
};

const StackFrame = struct {
    container_node_index: NodeIndex,
    container_start: usize,
    is_dict: bool,
    last_child_index: NodeIndex,
    child_count: u32,
    prev_key: ?Span,
    expecting_value: bool,
    current_key: Span,
};

fn validate_source_len(source_len: usize) ParseError!void {
    if (source_len > std.math.maxInt(u32)) return error.SourceTooLarge;
}

fn report_error(options: ParseOptions, code: ParseError, offset: u32) ParseError {
    if (options.diagnostic) |diagnostic| diagnostic.* = .{ .code = code, .offset = offset };
    return code;
}

pub const Parser = struct {
    source: []const u8,
    pos: usize,
    nodes: []Node,
    nodes_count: usize,
    stack: [depth_max]StackFrame,
    stack_len: usize,
    options: ParseOptions,

    pub fn init(
        source: []const u8,
        node_buffer: []Node,
        options: ParseOptions,
    ) ParseError!Parser {
        if (options.diagnostic) |diagnostic| diagnostic.* = null;
        validate_source_len(source.len) catch |err| return report_error(options, err, 0);
        if (node_buffer.len < 2) return report_error(options, error.BufferTooSmall, 0);
        node_buffer[@backingInt(NodeIndex.null)] = .{
            .key = .{},
            .raw = .{},
            .first_child = .null,
            .next_sibling = .null,
            .child_count = 0,
            .data = .{ .integer = 0 },
        };
        return .{
            .source = source,
            .pos = 0,
            .nodes = node_buffer,
            .nodes_count = 1,
            .stack = undefined,
            .stack_len = 0,
            .options = options,
        };
    }

    fn fail(self: *Parser, code: ParseError, offset: usize) ParseError {
        std.debug.assert(offset <= self.source.len);
        return report_error(self.options, code, @intCast(offset));
    }

    fn span(self: *const Parser, start: usize) Span {
        std.debug.assert(start <= self.pos and self.pos <= self.source.len);
        return .{ .start = @intCast(start), .end = @intCast(self.pos) };
    }

    fn peek(self: *const Parser) ?u8 {
        if (self.pos >= self.source.len) return null;
        return self.source[self.pos];
    }

    fn next(self: *Parser) ?u8 {
        if (self.pos >= self.source.len) return null;
        const b = self.source[self.pos];
        self.pos += 1;
        return b;
    }

    fn allocate_node(self: *Parser, start: usize) ParseError!NodeIndex {
        if (self.nodes_count >= self.nodes.len or
            self.nodes_count >= std.math.maxInt(u32)) return self.fail(error.BufferTooSmall, start);
        const index: NodeIndex = @fromBackingInt(@as(u32, @intCast(self.nodes_count)));
        self.nodes_count += 1;
        return index;
    }

    fn link_child(self: *Parser, child_idx: NodeIndex, key: Span) void {
        std.debug.assert(child_idx != .null and @backingInt(child_idx) < self.nodes_count);
        std.debug.assert(self.stack_len <= depth_max);
        if (self.stack_len == 0) return;
        const frame = &self.stack[self.stack_len - 1];

        self.nodes[@backingInt(child_idx)].key = key;
        if (frame.last_child_index == .null) {
            self.nodes[@backingInt(frame.container_node_index)].first_child = child_idx;
        } else {
            self.nodes[@backingInt(frame.last_child_index)].next_sibling = child_idx;
        }
        frame.last_child_index = child_idx;
        frame.child_count += 1;
    }

    fn parse_integer_digits(self: *Parser, digits_start: usize) ParseError!void {
        for (self.source[self.pos..], 0..) |b, count| {
            if (b == 'e') break;
            if (b < '0' or b > '9') return self.fail(error.InvalidFormat, self.pos);
            if (count >= integer_digits_max) return self.fail(error.Overflow, self.pos);
            self.pos += 1;
        } else {
            return self.fail(error.UnexpectedEof, self.pos);
        }
        const digits = self.source[digits_start..self.pos];
        if (digits.len == 0) return self.fail(error.InvalidFormat, self.pos);
        if (digits.len > 1 and digits[0] == '0') return self.fail(error.LeadingZero, digits_start);
    }

    fn parse_integer(self: *Parser) ParseError!i64 {
        if (self.next() != 'i') return self.fail(error.InvalidFormat, self.pos);
        const start = self.pos;
        var is_neg = false;

        const first = self.peek() orelse return self.fail(error.UnexpectedEof, self.pos);
        if (first == '-') {
            is_neg = true;
            _ = self.next();
        }

        const digits_start = self.pos;
        try self.parse_integer_digits(digits_start);
        const digits = self.source[digits_start..self.pos];

        if (is_neg and digits.len == 1 and digits[0] == '0') {
            return self.fail(error.NegativeZero, start);
        }

        _ = self.next();
        const raw_digits = self.source[start .. self.pos - 1];
        return std.fmt.parseInt(i64, raw_digits, 10) catch {
            return self.fail(error.Overflow, start);
        };
    }

    fn parse_string(self: *Parser) ParseError!Span {
        std.debug.assert(self.pos <= self.source.len);
        const len_start = self.pos;
        for (self.source[self.pos..]) |b| {
            if (b == ':') break;
            if (b < '0' or b > '9') return self.fail(error.InvalidFormat, self.pos);
            self.pos += 1;
        } else {
            return self.fail(error.UnexpectedEof, self.pos);
        }

        const len_slice = self.source[len_start..self.pos];
        if (len_slice.len == 0) return self.fail(error.InvalidFormat, self.pos);
        if (len_slice.len > 1 and len_slice[0] == '0') {
            return self.fail(error.LeadingZero, len_start);
        }

        _ = self.next();
        const str_len = std.fmt.parseInt(usize, len_slice, 10) catch {
            return self.fail(error.Overflow, len_start);
        };
        if (str_len > self.source.len - self.pos) {
            return self.fail(error.UnexpectedEof, self.source.len);
        }

        const content_start = self.pos;
        self.pos += str_len;
        return self.span(content_start);
    }

    fn validate_dict_key(self: *Parser, key: Span, start: usize) ParseError!void {
        const frame = &self.stack[self.stack_len - 1];
        const keys_max = @min(self.options.dict_keys_max, dict_keys_limit);
        if (frame.child_count >= keys_max) return self.fail(error.TooManyKeys, start);
        if (self.options.key_order == .unordered) {
            try self.reject_repeated_key(frame, key, start);
        } else if (frame.prev_key) |prev_key| {
            switch (std.mem.order(
                u8,
                self.source[prev_key.start..prev_key.end],
                self.source[key.start..key.end],
            )) {
                .lt => {},
                .eq => return self.fail(error.DuplicateKey, start),
                .gt => return self.fail(error.UnsortedKeys, start),
            }
        }
        frame.prev_key = key;
        frame.current_key = key;
        frame.expecting_value = true;
    }

    fn reject_repeated_key(
        self: *Parser,
        frame: *const StackFrame,
        key: Span,
        start: usize,
    ) ParseError!void {
        const text = self.source[key.start..key.end];
        var child = self.nodes[@backingInt(frame.container_node_index)].first_child;
        while (child != .null) {
            const node = self.nodes[@backingInt(child)];
            if (std.mem.eql(u8, self.source[node.key.start..node.key.end], text))
                return self.fail(error.DuplicateKey, start);
            child = node.next_sibling;
        }
    }

    fn start_container(self: *Parser, is_dict: bool, start: usize) ParseError!void {
        if (self.stack_len >= depth_max) return self.fail(error.NestingTooDeep, start);
        const key = try self.resolve_target_key(start);

        const node_idx = try self.allocate_node(start);
        self.nodes[@backingInt(node_idx)] = .{
            .key = key,
            .raw = .{},
            .first_child = .null,
            .next_sibling = .null,
            .child_count = 0,
            .data = if (is_dict) .dict else .list,
        };
        self.link_child(node_idx, key);

        self.stack[self.stack_len] = .{
            .container_node_index = node_idx,
            .container_start = start,
            .is_dict = is_dict,
            .last_child_index = .null,
            .child_count = 0,
            .prev_key = null,
            .expecting_value = false,
            .current_key = .{},
        };
        self.stack_len += 1;
    }

    fn end_container(self: *Parser) ParseError!void {
        if (self.stack_len == 0) return self.fail(error.InvalidFormat, self.pos - 1);
        const frame = self.stack[self.stack_len - 1];
        if (frame.is_dict and frame.expecting_value) {
            return self.fail(error.InvalidFormat, self.pos - 1);
        }

        self.nodes[@backingInt(frame.container_node_index)].child_count = frame.child_count;
        self.nodes[@backingInt(frame.container_node_index)].raw = self.span(frame.container_start);
        self.stack_len -= 1;
    }

    fn resolve_target_key(self: *Parser, start: usize) ParseError!Span {
        if (self.stack_len == 0) return .{};
        const frame = &self.stack[self.stack_len - 1];
        if (!frame.is_dict) return .{};
        if (!frame.expecting_value) return self.fail(error.InvalidFormat, start);
        frame.expecting_value = false;
        return frame.current_key;
    }

    fn handle_integer(self: *Parser, start: usize) ParseError!void {
        const key = try self.resolve_target_key(start);
        const val = try self.parse_integer();
        const node_idx = try self.allocate_node(start);
        self.nodes[@backingInt(node_idx)] = .{
            .key = key,
            .raw = self.span(start),
            .first_child = .null,
            .next_sibling = .null,
            .child_count = 0,
            .data = .{ .integer = val },
        };
        self.link_child(node_idx, key);
    }

    fn handle_string(self: *Parser, start: usize) ParseError!void {
        if (self.stack_len > 0) {
            const frame = &self.stack[self.stack_len - 1];
            if (frame.is_dict and !frame.expecting_value) {
                const key = try self.parse_string();
                return self.validate_dict_key(key, start);
            }
        }
        const key = try self.resolve_target_key(start);
        const str = try self.parse_string();
        const node_idx = try self.allocate_node(start);
        self.nodes[@backingInt(node_idx)] = .{
            .key = key,
            .raw = self.span(start),
            .first_child = .null,
            .next_sibling = .null,
            .child_count = 0,
            .data = .{ .string = str },
        };
        self.link_child(node_idx, key);
    }

    pub fn parse(self: *Parser) ParseError!Tree {
        return self.parse_mode(.complete);
    }

    pub fn parse_prefix(self: *Parser) ParseError!Tree {
        return self.parse_mode(.prefix);
    }

    fn parse_mode(self: *Parser, mode: enum { complete, prefix }) ParseError!Tree {
        if (self.pos != 0 or self.nodes_count != 1) return self.fail(error.InvalidFormat, self.pos);
        if (self.source.len == 0) return self.fail(error.UnexpectedEof, self.pos);
        const root_index: NodeIndex = @fromBackingInt(@as(u32, 1));

        while (self.pos < self.source.len) {
            const start = self.pos;
            const b = self.peek() orelse break;
            switch (b) {
                'i' => try self.handle_integer(start),
                '0'...'9' => try self.handle_string(start),
                'l' => {
                    _ = self.next();
                    try self.start_container(false, start);
                },
                'd' => {
                    _ = self.next();
                    try self.start_container(true, start);
                },
                'e' => {
                    _ = self.next();
                    try self.end_container();
                },
                else => return self.fail(error.InvalidFormat, self.pos),
            }
            std.debug.assert(self.pos > start and self.pos <= self.source.len);
            if (self.stack_len == 0) break;
        }

        if (self.stack_len != 0) return self.fail(error.UnexpectedEof, self.pos);
        if (mode == .complete and self.pos != self.source.len) {
            return self.fail(error.InvalidFormat, self.pos);
        }
        std.debug.assert(self.nodes_count > @backingInt(root_index));

        return Tree{
            .source = self.source[0..self.pos],
            .nodes = self.nodes[0..self.nodes_count],
            .root_index = root_index,
            .allocated_buffer = null,
        };
    }
};

pub fn parse_with_buffer(
    source: []const u8,
    node_buffer: []Node,
    options: ParseOptions,
) ParseError!Tree {
    var parser = try Parser.init(source, node_buffer, options);
    return parser.parse();
}

pub fn parse_prefix_with_buffer(
    source: []const u8,
    node_buffer: []Node,
    options: ParseOptions,
) ParseError!Tree {
    var parser = try Parser.init(source, node_buffer, options);
    return parser.parse_prefix();
}

pub fn parse_alloc(
    allocator: std.mem.Allocator,
    source: []const u8,
    nodes_capacity_max: usize,
    options: ParseOptions,
) !Tree {
    if (options.diagnostic) |diagnostic| diagnostic.* = null;
    validate_source_len(source.len) catch |err| return report_error(options, err, 0);
    const buffer = try allocator.alloc(Node, nodes_capacity_max);
    errdefer allocator.free(buffer);

    var parser = try Parser.init(source, buffer, options);
    var tree = try parser.parse();
    tree.allocated_buffer = buffer;
    return tree;
}

test "bencode: valid integers" {
    var node_buf: [32]Node = undefined;

    const t1 = try parse_with_buffer("i42e", &node_buf, .{});
    try std.testing.expectEqual(@as(i64, 42), t1.root().?.data.integer);
    try std.testing.expectEqualStrings("i42e", t1.bytes(t1.root().?.raw).?);

    const t2 = try parse_with_buffer("i-42e", &node_buf, .{});
    try std.testing.expectEqual(@as(i64, -42), t2.root().?.data.integer);

    const t3 = try parse_with_buffer("i0e", &node_buf, .{});
    try std.testing.expectEqual(@as(i64, 0), t3.root().?.data.integer);

    const t4 = try parse_with_buffer("i9223372036854775807e", &node_buf, .{});
    try std.testing.expectEqual(std.math.maxInt(i64), t4.root().?.data.integer);

    const t5 = try parse_with_buffer("i-9223372036854775808e", &node_buf, .{});
    try std.testing.expectEqual(std.math.minInt(i64), t5.root().?.data.integer);
}

test "bencode: integer errors" {
    var node_buf: [16]Node = undefined;

    try std.testing.expectError(error.NegativeZero, parse_with_buffer("i-0e", &node_buf, .{}));
    try std.testing.expectError(error.LeadingZero, parse_with_buffer("i03e", &node_buf, .{}));
    try std.testing.expectError(error.LeadingZero, parse_with_buffer("i-03e", &node_buf, .{}));
    try std.testing.expectError(error.InvalidFormat, parse_with_buffer("ie", &node_buf, .{}));
    try std.testing.expectError(error.InvalidFormat, parse_with_buffer("i-e", &node_buf, .{}));
    try std.testing.expectError(error.UnexpectedEof, parse_with_buffer("i42", &node_buf, .{}));
    try std.testing.expectError(error.InvalidFormat, parse_with_buffer("ixye", &node_buf, .{}));
}

test "bencode: valid byte strings" {
    var node_buf: [16]Node = undefined;

    const t1 = try parse_with_buffer("4:spam", &node_buf, .{});
    try std.testing.expectEqualStrings("spam", t1.bytes(t1.root().?.data.string).?);
    try std.testing.expectEqualStrings("4:spam", t1.bytes(t1.root().?.raw).?);

    const t2 = try parse_with_buffer("0:", &node_buf, .{});
    try std.testing.expectEqualStrings("", t2.bytes(t2.root().?.data.string).?);

    const t3 = try parse_with_buffer("5:a\x00b\xffc", &node_buf, .{});
    try std.testing.expectEqualStrings("a\x00b\xffc", t3.bytes(t3.root().?.data.string).?);
}

test "bencode: string errors" {
    var node_buf: [16]Node = undefined;

    try std.testing.expectError(error.UnexpectedEof, parse_with_buffer("5:spam", &node_buf, .{}));
    try std.testing.expectError(error.UnexpectedEof, parse_with_buffer("4:", &node_buf, .{}));
    try std.testing.expectError(error.LeadingZero, parse_with_buffer("04:spam", &node_buf, .{}));
    try std.testing.expectError(error.InvalidFormat, parse_with_buffer("4spam", &node_buf, .{}));
}

test "bencode: iterative lists without recursion" {
    var node_buf: [32]Node = undefined;

    const t1 = try parse_with_buffer("le", &node_buf, .{});
    try std.testing.expectEqual(@as(u32, 0), t1.root().?.child_count);

    const t2 = try parse_with_buffer("l4:spami42ee", &node_buf, .{});
    try std.testing.expectEqual(@as(u32, 2), t2.root().?.child_count);
    const item1 = t2.get_node(t2.root().?.first_child).?;
    try std.testing.expectEqualStrings("spam", t2.bytes(item1.data.string).?);
    const item2 = t2.get_node(item1.next_sibling).?;
    try std.testing.expectEqual(@as(i64, 42), item2.data.integer);

    const t3 = try parse_with_buffer("ll5:innerei1ee", &node_buf, .{});
    try std.testing.expectEqual(@as(u32, 2), t3.root().?.child_count);
    const inner_list = t3.get_node(t3.root().?.first_child).?;
    try std.testing.expectEqual(@as(u32, 1), inner_list.child_count);
    const inner_str = t3.get_node(inner_list.first_child).?;
    try std.testing.expectEqualStrings("inner", t3.bytes(inner_str.data.string).?);
}

test "bencode: dictionaries" {
    var node_buf: [32]Node = undefined;

    const t1 = try parse_with_buffer("de", &node_buf, .{});
    try std.testing.expectEqual(@as(u32, 0), t1.root().?.child_count);

    const t2 = try parse_with_buffer("d3:bar4:spam3:fooi42ee", &node_buf, .{});
    try std.testing.expectEqual(@as(u32, 2), t2.root().?.child_count);

    const bar_idx = t2.get(t2.root_index, "bar");
    try std.testing.expect(bar_idx != null);
    try std.testing.expectEqualStrings("spam", t2.bytes(t2.get_node(bar_idx.?).?.data.string).?);

    const foo_idx = t2.get(t2.root_index, "foo");
    try std.testing.expect(foo_idx != null);
    try std.testing.expectEqual(@as(i64, 42), t2.get_node(foo_idx.?).?.data.integer);

    try std.testing.expect(t2.get(t2.root_index, "missing") == null);
}

test "bencode: nested dictionaries and raw slice extraction" {
    var node_buf: [32]Node = undefined;

    const raw_torrent = "d4:infod6:lengthi1024eee";
    const tree = try parse_with_buffer(raw_torrent, &node_buf, .{});

    const info_idx = tree.get(tree.root_index, "info").?;
    const info_node = tree.get_node(info_idx).?;
    try std.testing.expectEqualStrings("d6:lengthi1024ee", tree.bytes(info_node.raw).?);

    const len_idx = tree.get(info_idx, "length").?;
    try std.testing.expectEqual(@as(i64, 1024), tree.get_node(len_idx).?.data.integer);
}

test "bencode: dictionary validation and stack overflow protection" {
    var node_buf: [16]Node = undefined;

    try std.testing.expectError(
        error.UnsortedKeys,
        parse_with_buffer("d1:bi1e1:ai2ee", &node_buf, .{}),
    );
    try std.testing.expectError(
        error.DuplicateKey,
        parse_with_buffer("d1:ai1e1:ai2ee", &node_buf, .{}),
    );
    try std.testing.expectError(error.InvalidFormat, parse_with_buffer("di1ei2ee", &node_buf, .{}));

    var deep_buf: [130]u8 = undefined;
    @memset(deep_buf[0..65], 'l');
    @memset(deep_buf[65..130], 'e');
    var big_nodes: [130]Node = undefined;
    try std.testing.expectError(
        error.NestingTooDeep,
        parse_with_buffer(deep_buf[0..130], &big_nodes, .{}),
    );
}

test "bencode: parse_alloc with leak detection" {
    const allocator = std.testing.allocator;
    const tree = try parse_alloc(allocator, "d3:bar4:spam3:fooi42ee", 16, .{});
    defer tree.deinit(allocator);

    const foo_idx = tree.get(tree.root_index, "foo").?;
    try std.testing.expectEqual(@as(i64, 42), tree.get_node(foo_idx).?.data.integer);
}

test "bencode: unordered key mode accepts any order and still rejects repeated keys" {
    var nodes: [16]Node = undefined;
    try std.testing.expectError(
        error.UnsortedKeys,
        parse_with_buffer("d1:bi1e1:ai2ee", &nodes, .{}),
    );
    const unordered: ParseOptions = .{ .key_order = .unordered };
    const tree = try parse_with_buffer("d1:bi1e1:ad1:yi3e1:xi4eee", &nodes, unordered);
    const inner = tree.get(tree.root_index, "a").?;
    const inner_x = tree.get_node(tree.get(inner, "x").?).?;
    try std.testing.expectEqual(@as(i64, 4), inner_x.data.integer);
    const outer_b = tree.get_node(tree.get(tree.root_index, "b").?).?;
    try std.testing.expectEqual(@as(i64, 1), outer_b.data.integer);
    const repeated = [_][]const u8{ "d1:ai1e1:ai2ee", "d1:ai1e1:bi2e1:ai3ee", "d1:ad0:i1e0:i2eee" };
    for (repeated) |input| {
        const parsed = parse_with_buffer(input, &nodes, unordered);
        try std.testing.expectError(error.DuplicateKey, parsed);
    }
}

test "bencode: buffer too small" {
    var small_buf: [2]Node = undefined;
    try std.testing.expectError(
        error.BufferTooSmall,
        parse_with_buffer("l4:spami42ee", &small_buf, .{}),
    );
}

test "bencode: rejects multiple roots and duplicate empty keys" {
    var nodes: [8]Node = undefined;
    for ([_][]const u8{ "i1ei2e", "0:0:", "i1ele", "lei1e", "deextra", "e", "d0:e" }) |input| {
        try std.testing.expectError(error.InvalidFormat, parse_with_buffer(input, &nodes, .{}));
    }
    try std.testing.expectError(error.DuplicateKey, parse_with_buffer("d0:i1e0:i2ee", &nodes, .{}));
    const tree = try parse_with_buffer("d0:i1e1:ai2ee", &nodes, .{});
    const empty_key = tree.get(tree.root_index, "").?;
    try std.testing.expectEqual(@as(i64, 1), tree.get_node(empty_key).?.data.integer);
}

test "bencode: all truncated prefixes" {
    var nodes: [16]Node = undefined;
    const input = "d1:ali42e4:spamee";
    for (0..input.len) |len| {
        try std.testing.expectError(
            error.UnexpectedEof,
            parse_with_buffer(input[0..len], &nodes, .{}),
        );
    }
    _ = try parse_with_buffer(input, &nodes, .{});
}

test "bencode: numeric overflows" {
    var nodes: [8]Node = undefined;
    for ([_][]const u8{
        "i9223372036854775808e",
        "i-9223372036854775809e",
        "i999999999999999999999999999999999999e",
        "999999999999999999999999999999999999:",
    }) |input| {
        try std.testing.expectError(error.Overflow, parse_with_buffer(input, &nodes, .{}));
    }
    var input_buffer: [64]u8 = undefined;
    const input = try std.fmt.bufPrint(&input_buffer, "{d}:", .{std.math.maxInt(usize)});
    try std.testing.expectError(error.UnexpectedEof, parse_with_buffer(input, &nodes, .{}));
}

test "bencode: exact capacity and empty buffers" {
    var nodes: [4]Node = undefined;
    try std.testing.expectError(error.BufferTooSmall, parse_with_buffer("i1e", nodes[0..0], .{}));
    try std.testing.expectError(error.BufferTooSmall, parse_with_buffer("i1e", nodes[0..1], .{}));
    const tree = try parse_with_buffer("li1ei2ee", &nodes, .{});
    try std.testing.expectEqual(@as(usize, 4), tree.nodes.len);
    try std.testing.expect(tree.get_node(.null) == null);
    try std.testing.expect(tree.get_node(@fromBackingInt(@intCast(4))) == null);
    try std.testing.expect(tree.get(.null, "key") == null);
    try std.testing.expect(tree.get(@fromBackingInt(@intCast(4)), "key") == null);
    try std.testing.expectError(
        error.BufferTooSmall,
        parse_with_buffer("li1ei2ee", nodes[0..3], .{}),
    );
}

test "bencode: exact depth and overflow" {
    var source: [(depth_max + 1) * 2]u8 = undefined;
    var nodes: [depth_max + 2]Node = undefined;
    @memset(source[0..depth_max], 'l');
    @memset(source[depth_max .. depth_max * 2], 'e');
    _ = try parse_with_buffer(source[0 .. depth_max * 2], &nodes, .{});
    @memset(source[0 .. depth_max + 1], 'l');
    @memset(source[depth_max + 1 ..], 'e');
    try std.testing.expectError(error.NestingTooDeep, parse_with_buffer(&source, &nodes, .{}));
}

test "bencode: startup allocations freed on error" {
    const allocator = std.testing.allocator;
    try std.testing.expectError(error.InvalidFormat, parse_alloc(allocator, "i1ei2e", 8, .{}));
    try std.testing.expectError(error.UnexpectedEof, parse_alloc(allocator, "li1e", 8, .{}));
    try std.testing.expectError(error.BufferTooSmall, parse_alloc(allocator, "li1ee", 2, .{}));
    try std.testing.expectError(error.BufferTooSmall, parse_alloc(allocator, "i1e", 0, .{}));
}

test "bencode: dictionary keys limit" {
    var source: [9 * (dict_keys_max + 1) + 2]u8 = undefined;
    var nodes: [dict_keys_max + 3]Node = undefined;
    source[0] = 'd';
    for (0..dict_keys_max + 1) |index| {
        const start = 1 + index * 9;
        _ = try std.fmt.bufPrint(source[start .. start + 9], "4:{d:0>4}i0e", .{index});
    }
    const end = 1 + 9 * dict_keys_max;
    source[end] = 'e';
    const tree = try parse_with_buffer(source[0 .. end + 1], &nodes, .{});
    try std.testing.expectEqual(dict_keys_max, tree.root().?.child_count);
    source[end] = '4';
    source[source.len - 1] = 'e';
    var diagnostic: ?Diagnostic = null;
    try std.testing.expectError(error.TooManyKeys, parse_with_buffer(
        &source,
        &nodes,
        .{ .diagnostic = &diagnostic },
    ));
    try std.testing.expectEqual(error.TooManyKeys, diagnostic.?.code);
    try std.testing.expectEqual(@as(u32, @intCast(end)), diagnostic.?.offset);
}

test "bencode: diagnostics locate errors in bytes" {
    const Case = struct { input: []const u8, code: ParseError, offset: u32 };
    const cases = [_]Case{
        .{ .input = "", .code = error.UnexpectedEof, .offset = 0 },
        .{ .input = "ixye", .code = error.InvalidFormat, .offset = 1 },
        .{ .input = "i03e", .code = error.LeadingZero, .offset = 1 },
        .{ .input = "i-0e", .code = error.NegativeZero, .offset = 1 },
        .{ .input = "i9223372036854775808e", .code = error.Overflow, .offset = 1 },
        .{ .input = "04:spam", .code = error.LeadingZero, .offset = 0 },
        .{ .input = "5:spam", .code = error.UnexpectedEof, .offset = 6 },
        .{ .input = "li1e", .code = error.UnexpectedEof, .offset = 4 },
        .{ .input = "i1ei2e", .code = error.InvalidFormat, .offset = 3 },
        .{ .input = "d1:ai1e1:ai2ee", .code = error.DuplicateKey, .offset = 7 },
        .{ .input = "d0:i1e0:i2ee", .code = error.DuplicateKey, .offset = 6 },
        .{ .input = "d1:bi1e1:ai2ee", .code = error.UnsortedKeys, .offset = 7 },
        .{ .input = "d1:ae", .code = error.InvalidFormat, .offset = 4 },
        .{ .input = "di1ee", .code = error.InvalidFormat, .offset = 1 },
        .{ .input = "l2:éxe", .code = error.InvalidFormat, .offset = 5 },
    };
    var nodes: [8]Node = undefined;
    var diagnostic: ?Diagnostic = null;
    for (cases) |case| {
        try std.testing.expectError(case.code, parse_with_buffer(
            case.input,
            &nodes,
            .{ .diagnostic = &diagnostic },
        ));
        try std.testing.expectEqual(case.code, diagnostic.?.code);
        try std.testing.expectEqual(case.offset, diagnostic.?.offset);
    }
    _ = try parse_with_buffer("i1e", &nodes, .{ .diagnostic = &diagnostic });
    try std.testing.expect(diagnostic == null);
}

test "bencode: diagnostics of limits and startup allocation" {
    var nodes: [depth_max + 2]Node = undefined;
    var diagnostic: ?Diagnostic = null;
    const options: ParseOptions = .{ .diagnostic = &diagnostic };
    try std.testing.expectError(
        error.BufferTooSmall,
        parse_with_buffer("i1e", nodes[0..0], options),
    );
    try std.testing.expectEqual(@as(u32, 0), diagnostic.?.offset);
    try std.testing.expectError(
        error.BufferTooSmall,
        parse_with_buffer("li1ee", nodes[0..2], options),
    );
    try std.testing.expectEqual(@as(u32, 1), diagnostic.?.offset);
    var deep: [depth_max + 1]u8 = undefined;
    @memset(&deep, 'l');
    try std.testing.expectError(error.NestingTooDeep, parse_with_buffer(&deep, &nodes, options));
    try std.testing.expectEqual(@as(u32, depth_max), diagnostic.?.offset);
    try std.testing.expectError(error.InvalidFormat, parse_alloc(
        std.testing.allocator,
        "i1ex",
        8,
        options,
    ));
    try std.testing.expectEqual(error.InvalidFormat, diagnostic.?.code);
    try std.testing.expectEqual(@as(u32, 3), diagnostic.?.offset);
    const tree = try parse_alloc(std.testing.allocator, "i1e", 8, options);
    defer tree.deinit(std.testing.allocator);
    try std.testing.expect(diagnostic == null);
}

test "bencode: spans recover source bytes without copy" {
    var nodes: [8]Node = undefined;
    const input = "d0:0:1:al3:a\x00bee";
    const tree = try parse_with_buffer(input, &nodes, .{});
    const empty = tree.get_node(tree.get(tree.root_index, "").?).?;
    try std.testing.expectEqualStrings("", tree.bytes(empty.key).?);
    try std.testing.expectEqualStrings("", tree.bytes(empty.data.string).?);
    const list = tree.get_node(tree.get(tree.root_index, "a").?).?;
    const string = tree.get_node(list.first_child).?;
    const bytes = tree.bytes(string.data.string).?;
    try std.testing.expectEqualStrings("a\x00b", bytes);
    try std.testing.expectEqual(
        @intFromPtr(input.ptr) + string.data.string.start,
        @intFromPtr(bytes.ptr),
    );
    try std.testing.expectEqualStrings(input, tree.bytes(tree.root().?.raw).?);
    try std.testing.expect(tree.bytes(.{ .start = 2, .end = 1 }) == null);
    try std.testing.expect(tree.bytes(.{ .end = @intCast(input.len + 1) }) == null);
    try std.testing.expectEqualStrings("", tree.bytes(.{
        .start = @intCast(input.len),
        .end = @intCast(input.len),
    }).?);
    try std.testing.expectEqual(@as(usize, 8), @sizeOf(Span));
}

test "bencode: u32 offsets limit without giant allocation" {
    try validate_source_len(std.math.maxInt(u32));
    if (std.math.maxInt(usize) > std.math.maxInt(u32)) {
        const source_len: usize = @as(usize, std.math.maxInt(u32)) + 1;
        try std.testing.expectError(error.SourceTooLarge, validate_source_len(source_len));
    }
}

test "bencode: fuzz arbitrary bytes" {
    const valid_sources = [_][]const u8{
        "i0e",
        "0:",
        "le",
        "de",
        "d0:0:1:al3:a\x00bee",
    };
    var nodes: [258]Node = undefined;
    for (valid_sources) |source| {
        const tree = try parse_with_buffer(source, &nodes, .{});
        try check_fuzz_tree(tree);
    }

    try std.testing.fuzz({}, fuzz_arbitrary_bytes, .{});
}

fn fuzz_arbitrary_bytes(_: void, smith: *std.testing.Smith) !void {
    var source_buffer: [512]u8 = undefined;
    const source_len = smith.index(source_buffer.len + 1);
    const source = source_buffer[0..source_len];
    for (source) |*byte| {
        byte.* = smith.value(u8);
    }

    var nodes: [258]Node = undefined;
    var diagnostic: ?Diagnostic = null;
    const tree = parse_with_buffer(source, &nodes, .{
        .diagnostic = &diagnostic,
    }) catch |err| {
        try std.testing.expect(diagnostic != null);
        try std.testing.expectEqual(err, diagnostic.?.code);
        try std.testing.expect(diagnostic.?.offset <= source.len);
        return;
    };

    try std.testing.expect(diagnostic == null);
    try check_fuzz_tree(tree);
}

fn check_fuzz_tree(tree: Tree) !void {
    try std.testing.expect(tree.root() != null);
    const root = tree.root().?;
    try std.testing.expectEqualStrings(
        tree.source,
        tree.bytes(root.raw) orelse return error.TestUnexpectedResult,
    );
    try std.testing.expect(root.next_sibling == .null);

    for (tree.nodes[1..], 1..) |node, index| {
        try std.testing.expect(tree.bytes(node.key) != null);
        try std.testing.expect(tree.bytes(node.raw) != null);
        try std.testing.expect(node.raw.start < node.raw.end);

        if (node.data == .string) {
            const span = node.data.string;
            try std.testing.expect(tree.bytes(span) != null);
            try std.testing.expect(span.start >= node.raw.start);
            try std.testing.expect(span.end <= node.raw.end);
        }
        if (node.data != .list and node.data != .dict) {
            try std.testing.expectEqual(@as(u32, 0), node.child_count);
        }

        try std.testing.expect(node.child_count < tree.nodes.len);
        var current = node.first_child;
        var previous_end = node.raw.start;
        for (0..node.child_count) |_| {
            try std.testing.expect(@backingInt(current) > index);
            const child = tree.get_node(current) orelse
                return error.TestUnexpectedResult;
            try std.testing.expect(child.raw.start >= previous_end);
            try std.testing.expect(child.raw.end <= node.raw.end);
            previous_end = child.raw.end;
            current = child.next_sibling;
        }
        try std.testing.expect(current == .null);
    }
}

test "bencode: explicit prefix mode leaves binary suffix unparsed" {
    const source = "d8:msg_typei1e5:piecei0ee\x00\xffi00e";
    var nodes: [16]Node = undefined;
    const tree = try parse_prefix_with_buffer(source, &nodes, .{});
    try std.testing.expectEqualStrings("d8:msg_typei1e5:piecei0ee", tree.source);
    try std.testing.expectEqual(@intFromPtr(source.ptr), @intFromPtr(tree.source.ptr));
    try std.testing.expectEqualStrings("\x00\xffi00e", source[tree.source.len..]);
    try std.testing.expectError(error.InvalidFormat, parse_with_buffer(source, &nodes, .{}));
    for (0..tree.source.len) |length| {
        try std.testing.expectError(
            error.UnexpectedEof,
            parse_prefix_with_buffer(source[0..length], &nodes, .{}),
        );
    }
}
