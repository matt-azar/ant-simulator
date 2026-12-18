const std = @import("std");

fn module(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, path: []const u8) *std.Build.Module {
    const engine = b.dependency("geonomos", .{ .target = target, .optimize = optimize });
    return b.createModule(.{
        .root_source_file = b.path(path),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "geonomos", .module = engine.module("geonomos") }},
    });
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const opt = b.standardOptimizeOption(.{});
    const exe = b.addExecutable(.{ .name = "ants", .root_module = module(b, target, opt, "src/main.zig") });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run a headless colony").dependOn(&run.step);
    const tests = b.addTest(.{ .root_module = exe.root_module });
    b.step("test", "Test the colony and checkpoints").dependOn(&b.addRunArtifact(tests).step);

    const wasm_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const wasm = b.addExecutable(.{ .name = "ants", .root_module = module(b, wasm_target, .small, "src/web.zig") });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    wasm.export_memory = true;
    wasm.stack_size = 12 * 1024 * 1024;
    const web = b.step("web", "Build the self-contained offline simulator");
    web.dependOn(&b.addInstallFile(wasm.getEmittedBin(), "web/ants.wasm").step);
    const bundle = b.addSystemCommand(&.{"python3"});
    bundle.addFileArg(b.path("tools/bundle.py"));
    bundle.addFileArg(wasm.getEmittedBin());
    inline for (.{ "web/index.html", "web/view.js", "web/art.js", "web/style.css", "NOTICE" }) |path| bundle.addFileArg(b.path(path));
    const html = bundle.addOutputFileArg("ant-simulator.html");
    web.dependOn(&b.addInstallFile(html, "web/ant-simulator.html").step);
}
