//! `std.net`: TCP sockets, whose work is the runtime's (`rig/net.zig`):
//! these are the functions `std/net.rig` binds. Each that may fail fails
//! with the address it is about, as the fields of its `net.Error` member
//! (`rig.failText`), made only as it fails: the address it was given, or
//! for a socket, the other end's, or a listener's own.

const std = @import("std");
const rig = @import("../runtime.zig");
const net = rig.net;

const Error = net.Error;

pub const watch = net.watch;
pub const local_port = net.local_port;
pub const close = net.close;
pub const batch_on = net.batch_on;
pub const share = net.share;
pub const end_writing = net.end_writing;
pub const release = net.release;

pub fn listen_on(addr: []const u8, out: rig.ErrSlot) Error!i64 {
    return net.listen_on(addr) catch |e| rig.failText(out, e, addr);
}

pub fn open_to(addr: []const u8, out: rig.ErrSlot) Error!i64 {
    return net.open_to(addr) catch |e| rig.failText(out, e, addr);
}

pub fn finish_connect(fd: i64, reg: i64, addr: []const u8, out: rig.ErrSlot) Error!void {
    return net.finish_connect(fd, reg) catch |e| rig.failText(out, e, addr);
}

pub fn accept_on(fd: i64, reg: i64, out: rig.ErrSlot) Error!i64 {
    return net.accept_on(fd, reg) catch |e| {
        var buf: [net.address_max]u8 = undefined;
        return rig.failText(out, e, net.address(fd, .own, &buf));
    };
}

pub fn read_from(fd: i64, reg: i64, into: *rig.String, max: i64, out: rig.ErrSlot) Error!i64 {
    return net.read_from(fd, reg, into, max) catch |e| {
        var buf: [net.address_max]u8 = undefined;
        return rig.failText(out, e, net.address(fd, .peer, &buf));
    };
}

pub fn write_to(fd: i64, reg: i64, bytes: []const u8, out: rig.ErrSlot) Error!void {
    return net.write_to(fd, reg, bytes) catch |e| {
        var buf: [net.address_max]u8 = undefined;
        return rig.failText(out, e, net.address(fd, .peer, &buf));
    };
}

