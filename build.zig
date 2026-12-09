const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const linkage = b.option(std.builtin.LinkMode, "linkage", "C library linkage (default: static)") orelse .static;

    const xml_mod = b.dependency("xml", .{}).module("xml");
    const ziggy_mod = b.dependency("ziggy", .{}).module("ziggy");
    const lib_imports: []const std.Build.Module.Import = &.{
        .{ .name = "xml", .module = xml_mod },
        .{ .name = "ziggy", .module = ziggy_mod },
    };

    // --- The library: the only place with invoice logic ---
    // Zig packages depending on zigferd use `dep.module("zigferd")`.
    const mod = b.addModule("zigferd", .{
        .root_source_file = b.path("src/root.zig"),
        .imports = lib_imports,
    });
    const imports: []const std.Build.Module.Import = &.{.{ .name = "zigferd", .module = mod }};

    // C ABI over the library, for non-Zig programs.
    const c_lib = b.addLibrary(.{
        .name = "zigferd",
        .linkage = linkage,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/c_api.zig"),
            .target = target,
            .optimize = optimize,
            .imports = imports,
        }),
    });
    c_lib.installHeader(b.path("include/zigferd.h"), "zigferd.h");
    const install_c_lib = b.addInstallArtifact(c_lib, .{});
    b.step("lib", "Build the C library and header").dependOn(&install_c_lib.step);
    b.getInstallStep().dependOn(&install_c_lib.step);

    // The same C ABI as a WebAssembly module, for the website.
    const wasm = b.addExecutable(.{
        .name = "zigferd",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/c_api.zig"),
            .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding }),
            .optimize = .ReleaseSmall,
            .imports = imports,
        }),
    });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    const install_wasm = b.addInstallArtifact(wasm, .{
        .dest_dir = .{ .override = .{ .custom = "../web" } },
    });
    b.step("wasm", "Build the WebAssembly module into web/").dependOn(&install_wasm.step);
    b.getInstallStep().dependOn(&install_wasm.step);

    // --- Applications ---
    const cli = addApp(b, "zigferd", "apps/cli/main.zig", target, optimize, imports);
    const vaxis_mod = b.dependency("vaxis", .{ .target = target, .optimize = optimize }).module("vaxis");
    const tui_imports: []const std.Build.Module.Import = &.{
        .{ .name = "zigferd", .module = mod },
        .{ .name = "vaxis", .module = vaxis_mod },
    };
    const tui = addApp(b, "zigferd-tui", "apps/tui/main.zig", target, optimize, tui_imports);

    const run_cli = b.addRunArtifact(cli);
    run_cli.addPassthruArgs();
    b.step("run", "Run the CLI: zig build run -- in.json [out.pdf]").dependOn(&run_cli.step);

    const run_tui = b.addRunArtifact(tui);
    run_tui.addPassthruArgs();
    b.step("tui", "Run the TUI: zig build tui [-- draft.json]").dependOn(&run_tui.step);

    // --- Tests ---
    const test_step = b.step("test", "Run tests");
    const test_roots = [_]struct { path: []const u8, imports: []const std.Build.Module.Import }{
        .{ .path = "src/root.zig", .imports = lib_imports },
        .{ .path = "src/c_api.zig", .imports = imports },
        .{ .path = "apps/tui/main.zig", .imports = tui_imports },
    };
    for (test_roots) |t| {
        const tests = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(t.path),
            .target = target,
            .optimize = optimize,
            .imports = t.imports,
        }) });
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }

    // Compiles and runs a C program against the header and library.
    const c_example = b.addExecutable(.{
        .name = "c-example",
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }),
    });
    c_example.root_module.addCSourceFile(.{ .file = b.path("examples/c/example.c") });
    c_example.root_module.linkLibrary(c_lib);
    const run_c_example = b.addRunArtifact(c_example);
    run_c_example.expectStdOutEqual("ok\n");
    test_step.dependOn(&run_c_example.step);
}

fn addApp(
    b: *std.Build,
    name: []const u8,
    path: []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    imports: []const std.Build.Module.Import,
) *std.Build.Step.Compile {
    const exe = b.addExecutable(.{
        .name = name,
        .root_module = b.createModule(.{
            .root_source_file = b.path(path),
            .target = target,
            .optimize = optimize,
            .imports = imports,
        }),
    });
    b.installArtifact(exe);
    return exe;
}
