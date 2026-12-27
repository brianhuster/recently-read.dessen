const std = @import("std");

pub fn build(b: *std.Build) void {
    const compressed = b.option(bool, "compressed", "Compressed (C) instructions (default: false)") orelse false;
    const target = b.resolveTargetQuery(.{
        .cpu_arch = .riscv32,
        .os_tag = .freestanding,
        .abi = .none,
        .cpu_model = .{ .explicit = &std.Target.riscv.cpu.generic_rv32 },
        .cpu_features_add = if (compressed)
            std.Target.riscv.featureSet(&.{ .m, .c })
        else
            std.Target.riscv.featureSet(&.{.m}),
    });
    const optimize = b.option(std.builtin.Optimize, "optimize", "Optimization mode (default: small)") orelse .small;

    const dsn = b.createModule(.{
        .root_source_file = b.path("dessen/sdk/dessen.zig"),
        .target = target,
        .optimize = optimize,
        .unwind_tables = .none,
    });

    const abi_tc = b.addTranslateC(.{
        .root_source_file = b.path("dessen/sdk/dessen_abi.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = false,
    });
    abi_tc.addIncludePath(b.path("dessen/sdk"));
    const abi = abi_tc.createModule();

    const root = b.createModule(.{
        .root_source_file = b.path("recent.zig"),
        .target = target,
        .optimize = optimize,
        .unwind_tables = .none,
        .imports = &.{
            .{ .name = "dsn", .module = dsn },
            .{ .name = "abi", .module = abi },
        },
    });
    root.addAssemblyFile(b.path("dessen/sdk/crt0.S"));
    root.addIncludePath(b.path("dessen/sdk"));

    const elf = b.addExecutable(.{
        .name = "recent_zig",
        .root_module = root,
    });
    elf.setLinkerScript(b.path("dessen/sdk/app.ld"));
    elf.link_gc_sections = true;

    const image = b.addObjCopy(elf.getEmittedBin(), .{ .format = .binary });
    const install_bin = b.addInstallBinFile(image.getOutput(), "app.bin");
    const install_manifest = b.addInstallBinFile(b.path("manifest.json"), "manifest.json");
    b.getInstallStep().dependOn(&install_bin.step);
    b.getInstallStep().dependOn(&install_manifest.step);
}
