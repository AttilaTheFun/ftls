"""Selectable implementation compiler for rules_swift libraries."""

load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("@build_bazel_rules_swift//swift:providers.bzl", "SwiftInfo")
load("@build_bazel_rules_swift//swift:swift.bzl", "swift_import", "swift_library")
load(":Toolchain.bzl", "FTLSFlagInfo")

_TYPE = Label("//Toolchain:type")
_ENABLED = Label("//Toolchain:use_ftls")

def _stock_interface(dep):
    # Depend on the public interface alone. A change to the stock
    # implementation still goes through the ordinary link dependencies.
    modules = [m for m in dep[SwiftInfo].direct_modules if m.swift]
    if len(modules) != 1:
        fail("%s must provide exactly one direct Swift module" % dep.label)
    interface = modules[0].swift.swiftinterface
    if not interface:
        fail("%s must emit a public .swiftinterface for FTLS (enable swift.emit_swiftinterface and swift.enable_library_evolution)" % dep.label)
    return interface

def _compile_impl(ctx):
    toolchain = ctx.toolchains[_TYPE]
    module = ctx.attr.module_name
    base = ctx.label.name + "/" + module
    obj = ctx.actions.declare_file(base + ".o")
    metadata = ctx.actions.declare_file(base + ".ftlsmodule")
    interface = ctx.actions.declare_file(base + ".swiftinterface")
    manifest = ctx.actions.declare_file(base + ".json")
    args = ctx.actions.args()
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    args.add("-target", toolchain.triple)
    args.add("-module-name", module)
    args.add("-swift-version", "6")
    args.add("-parse-as-library")
    args.add("-incremental")
    args.add("-O" if ctx.var["COMPILATION_MODE"] == "opt" else "-Onone")
    if ctx.attr.view_bodies:
        args.add("--ftls-view-bodies")
    if ctx.attr.enum_bodies:
        args.add("--ftls-enum-bodies")
    if ctx.attr.runtime:
        args.add("--ftls-runtime")
    args.add_all(ctx.attr.defines, before_each = "-D")
    if ctx.attr._timings[FTLSFlagInfo].value:
        args.add("--timings")
    if ctx.attr.type_checking != "explicit":
        args.add("--" + ctx.attr.type_checking)
    if ctx.attr.inference_limit:
        args.add("--inference-limit", str(ctx.attr.inference_limit))
    args.add("-c")
    args.add("-o", obj)
    args.add("-emit-module-path", metadata)
    args.add("-emit-module-interface-path", interface)
    args.add("--ftls-manifest", manifest)
    interfaces = ctx.files.imports + [_stock_interface(dep) for dep in ctx.attr.stock_deps]
    args.add_all(interfaces, before_each = "--ftls-import")
    args.add_all(ctx.files.srcs)
    ctx.actions.run(
        executable = toolchain.compiler,
        arguments = ["--ftls-multiline", args],
        inputs = ctx.files.srcs + interfaces,
        outputs = [obj, metadata, interface, manifest],
        mnemonic = "FTLSCompile",
        progress_message = "Compiling Swift module %s with FTLS" % module,
        execution_requirements = {
            "supports-workers": "1",
            "requires-worker-protocol": "json",
        },
        toolchain = _TYPE,
    )
    return [
        DefaultInfo(files = depset([obj])),
        OutputGroupInfo(
            interface = depset([interface]),
            metadata = depset([metadata]),
            manifest = depset([manifest]),
        ),
    ]

_compile = rule(
    implementation = _compile_impl,
    attrs = {
        "_timings": attr.label(default = Label("//Toolchain:timings"), providers = [FTLSFlagInfo]),
        "srcs": attr.label_list(mandatory = True, allow_files = [".swift"], allow_empty = False),
        "module_name": attr.string(mandatory = True),
        "view_bodies": attr.bool(),
        "runtime": attr.bool(),
        "enum_bodies": attr.bool(),
        "defines": attr.string_list(),
        "type_checking": attr.string(default = "fast", values = ["explicit", "fast", "compatible"]),
        "inference_limit": attr.int(),
        "stock_deps": attr.label_list(providers = [SwiftInfo]),
        "imports": attr.label_list(allow_files = [".ftlsmodule"]),
    },
    toolchains = [_TYPE],
)

def _native_library(
        name,
        srcs,
        module_name,
        deps,
        imports,
        visibility,
        tags,
        view_bodies,
        defines = [],
        runtime = False,
        enum_bodies = False,
        stock_deps = [],
        type_checking = "fast",
        inference_limit = None):
    """Select a stock swift_library or the FTLS implementation and swift_import.

    deps carries link dependencies in both modes. List corresponding FTLS
    metadata targets in imports for named imports in the implementation.
    """
    private = ["//visibility:private"]
    internal_tags = tags + ["manual"]
    native_impl = name + "_native"
    _compile(
        name = native_impl,
        module_name = module_name,
        srcs = srcs,
        imports = imports,
        stock_deps = stock_deps,
        type_checking = type_checking,
        inference_limit = inference_limit,
        view_bodies = view_bodies,
        runtime = runtime,
        enum_bodies = enum_bodies,
        defines = defines,
        visibility = private,
        tags = internal_tags,
    )
    for group in ["interface", "metadata", "manifest"]:
        native.filegroup(
            name = name + "_" + group,
            srcs = [":" + native_impl],
            output_group = group,
            visibility = private if group == "interface" else visibility,
            tags = internal_tags,
        )
    cc_library(
        name = name + "_objects",
        srcs = [":" + native_impl],
        visibility = private,
        tags = internal_tags,
    )
    swift_import(
        name = name + "_ftls",
        module_name = module_name,
        swiftinterface = ":" + name + "_interface",
        deps = deps + stock_deps + [":" + name + "_objects"] + ([Label("//:FTLSRuntime")] if runtime else []),
        visibility = visibility if view_bodies else private,
        tags = internal_tags,
    )

def ftls_native_library(name, srcs, module_name, visibility = None, tags = [], runtime = False, type_checking = "compatible"):
    """Compile the entire module with FTLS. No alternate implementation target."""
    _native_library(
        name, srcs, module_name, [], [], visibility, tags, False,
        runtime = runtime,
        type_checking = type_checking,
    )
    native.alias(name = name, actual = ":" + name + "_ftls", visibility = visibility, tags = tags)

def ftls_enum_bodies(name, srcs, module_name, visibility = None, tags = []):
    """Compile enum members. The consumer supplies Swift metadata and declaration-order tags."""
    _native_library(name, srcs, module_name, [], [], visibility, tags, False, runtime = True, enum_bodies = True)
    native.alias(name = name, actual = ":" + name + "_ftls", visibility = visibility, tags = tags)

def ftls_view_bodies(name, srcs, module_name, deps = [], visibility = None, tags = []):
    """Compile static view bodies. The consuming target selects the wrappers."""
    _native_library(name, srcs, module_name, deps, [], visibility, tags, True)
    native.alias(name = name, actual = ":" + name + "_ftls", visibility = visibility, tags = tags)

def ftls_swift_library(
        name,
        srcs,
        module_name,
        deps = [],
        imports = [],
        visibility = None,
        tags = [],
        defines = [],
        runtime = False,
        stock_deps = [],
        type_checking = "fast",
        inference_limit = None):
    """Select stock Swift or FTLS. stock_deps stay stock and export public interfaces."""
    if inference_limit != None and (type_checking != "compatible" or inference_limit < 1 or inference_limit > 100000):
        fail("inference_limit requires type_checking = \"compatible\" and a value in 1...100000")
    _native_library(
        name, srcs, module_name, deps, imports, visibility, tags, False,
        defines = defines,
        runtime = runtime,
        stock_deps = stock_deps,
        type_checking = type_checking,
        inference_limit = inference_limit,
    )
    swift_library(
        name = name + "_stock",
        module_name = module_name,
        srcs = srcs,
        features = ["swift.enable_v6"],
        deps = deps + stock_deps,
        copts = ["-D" + symbol for symbol in defines],
        visibility = ["//visibility:private"],
        tags = tags + ["manual"],
    )
    native.alias(
        name = name,
        actual = select({
            _ENABLED: ":" + name + "_ftls",
            "//conditions:default": ":" + name + "_stock",
        }),
        visibility = visibility,
        tags = tags,
    )
