"""Selectable implementation compiler for rules_swift libraries."""

load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("@build_bazel_rules_swift//swift:providers.bzl", "SwiftInfo")
load("@build_bazel_rules_swift//swift:swift.bzl", "swift_import", "swift_library")
load(":Toolchain.bzl", "FTLSFlagInfo")

_SWIFT = Label("@build_bazel_rules_swift//toolchains:toolchain_type")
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

# Projection of the selected rules_swift producer, not a filesystem search.
# Keep the configured target until the consumer actually selects an edge.
# In particular, a facade can have a private direct dependency.
_Producer = provider(fields = ["label", "configuration", "actions", "children"])

def _producer_impl(target, ctx):
    if SwiftInfo not in target:
        return []
    children = [d[_Producer] for d in getattr(ctx.rule.attr, "deps", []) if _Producer in d]
    return [_Producer(
        label = target.label,
        configuration = ctx.bin_dir.path,
        actions = [action for action in target.actions if action.mnemonic == "SwiftCompile"],
        children = children,
    )]

_producer = aspect(implementation = _producer_impl, attr_aspects = ["deps"])

def _value(args, flag, producer):
    values = [args[i + 1] for i in range(len(args) - 1) if args[i] == flag]
    if len(values) != 1:
        fail("%s needs one %s for a stock module projection" % (producer.label, flag))
    return values[0]

def _project(producer):
    if len(producer.actions) != 1:
        fail("%s must have one rules_swift SwiftCompile action" % producer.label)
    action = producer.actions[0]
    args = action.argv
    module = _value(args, "-module-name", producer)
    path = _value(args, "-emit-module-path", producer)
    modules = [f for f in action.outputs.to_list() if f.path == path]
    if len(modules) != 1 or modules[0].basename != module + ".swiftmodule":
        fail("missing output module for %s" % producer.label)
    source_names = [a for a in args if a.endswith(".swift")]
    selected = {a: True for a in source_names}
    inputs = []
    for arg in args:
        if arg.startswith("-module-alias"):
            fail("unsupported module alias for %s" % producer.label)
        if arg.startswith("-swift-module-file="):
            fields = arg.split("=")
            if len(fields) != 3 or fields[2].split("/")[-1] != fields[1] + ".swiftmodule":
                fail("unsupported explicit module input for %s" % producer.label)
            inputs.append(fields[2])
            selected[fields[2]] = True
    declared = {f.path: f for f in action.inputs.to_list() if f.path in selected}
    if not source_names or len(declared) != len(selected):
        fail("%s must declare its source files and explicit module inputs" % producer.label)
    return struct(
        description = struct(
            name = module,
            output = path,
            configuration = producer.configuration,
            target = _value(args, "-target", producer),
            swiftVersion = int(_value(args, "-swift-version", producer)),
            sources = source_names,
            moduleInputs = inputs,
        ),
        files = [declared[s] for s in source_names] + modules,
    )

def _stock_graph(ctx, args, metadata, triple):
    if not ctx.attr.source_deps:
        return []
    if not ctx.attr.runtime or ctx.attr.enum_bodies or ctx.attr.view_bodies or ctx.attr.mixed_imports:
        fail("stock module projection needs a native runtime library")
    producers = []
    inputs = []
    for dep in ctx.attr.source_deps:
        root = dep[_Producer]
        selected = _project(root)
        producers.append(selected)
        inputs.append(selected.description.output)
        if ctx.attr.follow_reexport:
            if len(root.children) != 1:
                fail("a one-hop re-export requires a single direct Swift dependency")
            child = _project(root.children[0])
            if child.description.output not in selected.description.moduleInputs:
                fail("re-exported module must be an explicit input of the facade")
            producers.append(child)
    consumer = struct(
        name = ctx.attr.module_name,
        output = metadata.path,
        configuration = ctx.bin_dir.path,
        target = triple,
        swiftVersion = int(ctx.attr.swift_version),
        sources = [f.path for f in ctx.files.srcs],
        moduleInputs = inputs,
    )
    graph = ctx.actions.declare_file(ctx.label.name + "/stock-inputs.json")
    ctx.actions.write(graph, json.encode(struct(
        consumer = consumer,
        producers = [p.description for p in producers],
    )))
    files = [f for p in producers for f in p.files]
    args.add("--ftls-stock-graph", graph)
    args.add_all(files, before_each = "--ftls-stock-input")
    return [graph] + files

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
    args.add("-swift-version", ctx.attr.swift_version)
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
    args.add_all(ctx.attr.mixed_imports, before_each = "--ftls-mixed-import")
    stock = _stock_graph(ctx, args, metadata, toolchain.triple)
    args.add_all(ctx.files.srcs)
    ctx.actions.run(
        executable = toolchain.compiler,
        arguments = ["--ftls-multiline", args],
        inputs = ctx.files.srcs + interfaces + stock,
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
        "swift_version": attr.string(mandatory = True, values = ["5", "6"]),
        "view_bodies": attr.bool(),
        "runtime": attr.bool(),
        "enum_bodies": attr.bool(),
        "defines": attr.string_list(),
        "type_checking": attr.string(default = "fast", values = ["explicit", "fast", "compatible"]),
        "inference_limit": attr.int(),
        "source_deps": attr.label_list(providers = [SwiftInfo], aspects = [_producer]),
        "follow_reexport": attr.bool(),
        "stock_deps": attr.label_list(providers = [SwiftInfo]),
        "mixed_imports": attr.string_list(),
        "imports": attr.label_list(allow_files = [".ftlsmodule"]),
    },
    toolchains = [_TYPE],
)

def _linux_frontend(ctx):
    toolchain = ctx.toolchains[_SWIFT].swift_toolchain
    tools = depset([
        tool
        for config in toolchain.tool_configs.values()
        for tool in config.additional_tools
        if type(tool) == "File"
    ])
    frontends = [f for f in tools.to_list() if f.path.endswith("/usr/bin/swift-frontend")]
    if len(frontends) != 1:
        fail("Expected one swift-frontend in the registered Swift toolchain")
    return frontends[0], tools

def _module_impl(ctx):
    # swift_import(swiftinterface = ...) unconditionally enables library
    # evolution. A stock conformer would then expect resilient dispatch
    # thunks and requirement descriptors absent from a fixed-layout object.
    # Serialize only FTLS's public declarations, with their own module flags.
    triple = ctx.toolchains[_TYPE].triple
    if triple != "aarch64-unknown-linux-gnu":
        fail("FTLS binary module imports require Linux ARM64")
    frontend, tools = _linux_frontend(ctx)
    base = ctx.label.name + "/"
    binary = ctx.actions.declare_file(base + ctx.attr.module_name + ".swiftmodule")
    args = ctx.actions.args()
    args.add(frontend)
    args.add("-target", triple)
    args.add("-module-name", ctx.attr.module_name)
    args.add("-compile-module-from-interface", ctx.file.interface)
    args.add("-o", binary)
    # Clang writes ephemeral, path-dependent files while loading SDK modules.
    # Keep them private to the action and out of the remote cache.
    ctx.actions.run_shell(
        mnemonic = "SwiftCompileFTLSInterface",
        command = """
set -eu
cache=$(mktemp -d "${TMPDIR:-/tmp}/ftls-module.XXXXXXXX")
trap 'rm -rf -- "$cache"' EXIT
"$@" -module-cache-path "$cache"
""",
        inputs = depset([ctx.file.interface], transitive = [tools]),
        arguments = [args],
        outputs = [binary],
        toolchain = _SWIFT,
    )
    return [DefaultInfo(files = depset([binary]))]

_module = rule(
    implementation = _module_impl,
    attrs = {
        "interface": attr.label(mandatory = True, allow_single_file = [".swiftinterface"]),
        "module_name": attr.string(mandatory = True),
    },
    toolchains = [_TYPE, _SWIFT],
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
        source_deps = [],
        follow_reexport = False,
        type_checking = "fast",
        mixed_imports = [],
        swift_version = "6",
        standalone = False,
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
        swift_version = swift_version,
        srcs = srcs,
        imports = imports,
        mixed_imports = mixed_imports,
        stock_deps = stock_deps,
        source_deps = source_deps,
        follow_reexport = follow_reexport,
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
    interface = ":" + name + "_interface"
    binary = None
    if standalone:
        # Whole modules here depend only on SDK declarations. Imports with
        # external Swift dependencies still need rules_swift's search paths.
        _module(
            name = name + "_module",
            interface = interface,
            module_name = module_name,
            visibility = private,
            tags = internal_tags,
        )
        binary = select({
            "@platforms//os:linux": ":" + name + "_module",
            "//conditions:default": None,
        })
        interface = select({
            "@platforms//os:linux": None,
            "//conditions:default": interface,
        })
    swift_import(
        name = name + "_ftls",
        module_name = module_name,
        swiftinterface = interface,
        swiftmodule = binary,
        deps = deps + source_deps + stock_deps + [":" + name + "_objects"] + ([Label("//:FTLSRuntime")] if runtime else []),
        visibility = visibility if view_bodies else private,
        tags = internal_tags,
    )

def ftls_native_library(name, srcs, module_name, visibility = None, tags = [], runtime = False, type_checking = "compatible", swift_version = "6", source_deps = [], follow_reexport = False):
    """Compile the entire module with FTLS. No alternate implementation target."""
    _native_library(
        name, srcs, module_name, [], [], visibility, tags, False,
        runtime = runtime,
        type_checking = type_checking,
        swift_version = swift_version,
        standalone = True,
        source_deps = source_deps,
        follow_reexport = follow_reexport,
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

def _primary_impl(ctx):
    # The official frontend needs all declarations, but only generates code
    # for files marked primary. It also writes the complete binary module in
    # a separate action. Both compilers therefore use the same nominal types.
    module = ctx.attr.module_name
    triple = ctx.toolchains[_TYPE].triple
    if triple != "aarch64-unknown-linux-gnu":
        fail("Mixed primary files require Linux ARM64")
    frontend, tools = _linux_frontend(ctx)
    swift_files = ctx.files.stock_srcs
    all_files = swift_files + ctx.files.ftls_srcs
    if len({f.basename: True for f in all_files}) != len(all_files):
        fail("Each source basename must occur once across the two partitions")
    modules = depset(transitive = [dep[SwiftInfo].transitive_modules for dep in ctx.attr.deps])
    direct = list(all_files)
    transitive = [tools]
    search = {}
    plugins = {}
    clang = {}
    available = {}
    for dependency in modules.to_list():
        if dependency.swift and dependency.swift.swiftmodule:
            available[dependency.name] = True
            artifact = dependency.swift.swiftmodule
            direct.append(artifact)
            search[artifact.dirname] = True
            for plugin in dependency.swift.plugins:
                direct.append(plugin.executable)
                plugins[plugin.executable.path + "#" + ",".join(plugin.module_names.to_list())] = True
        if dependency.clang and not dependency.is_system:
            context = dependency.clang.compilation_context
            transitive.append(context.headers)
            module_map = dependency.clang.module_map
            if type(module_map) == "File":
                direct.append(module_map)
                clang["-fmodule-map-file=" + module_map.path] = True
            for path in context.includes.to_list():
                clang["-I" + path] = True
            for path in context.system_includes.to_list():
                clang["-isystem" + path] = True
            for path in context.quote_includes.to_list():
                clang["-iquote" + path] = True
            for define in context.defines.to_list():
                clang["-D" + define] = True
    # SwiftPM product groups have no direct module. Check the same
    # module artifacts made available to the complete Swift frontend.
    # A mixed import only grants FTLS the name, with no declarations.
    for name in ctx.attr.mixed_imports:
        if name not in available:
            fail("Mixed import %s is missing from Swift dependencies" % name)
    inputs = depset(direct, transitive = transitive)
    base = ctx.label.name + "/"
    binary = ctx.actions.declare_file(base + module + ".swiftmodule")
    # Match the registered Linux driver's standard macro search path.
    # Calling swift-frontend directly bypasses the driver's plugin defaults.
    host = frontend.dirname.removesuffix("/bin") + "/lib/swift/host"
    options = [
        "-in-process-plugin-server-path",
        host + "/libSwiftInProcPluginServer.so",
        "-plugin-path",
        host + "/plugins",
        "-module-name",
        module,
        "-parse-as-library",
        "-target",
        triple,
        "-swift-version",
        ctx.attr.swift_version,
        "-O" if ctx.var["COMPILATION_MODE"] == "opt" else "-Onone",
    ]
    args = ctx.actions.args()
    for directory in search:
        options.extend(["-I", directory])
    for plugin in plugins:
        options.extend(["-load-plugin-executable", plugin])
    for flag in clang:
        options.extend(["-Xcc", flag])
    # Give each frontend invocation its own writable Clang module cache.
    # Linux sandboxes may mount the compiler's default home read-only.
    module_cache = ctx.actions.declare_directory(base + "module-cache")
    args.add("-module-cache-path", module_cache.path)
    args.add("-emit-module")
    args.add_all(options)
    args.add_all(all_files)
    args.add("-o", binary)
    ctx.actions.run(
        mnemonic = "SwiftMixedModule",
        executable = frontend,
        inputs = inputs,
        arguments = [args],
        outputs = [binary, module_cache],
        toolchain = _SWIFT,
    )
    objects = [ctx.actions.declare_file(base + f.basename + ".o") for f in swift_files]
    args = ctx.actions.args()
    primary_cache = ctx.actions.declare_directory(base + "primary-cache")
    args.add("-module-cache-path", primary_cache.path)
    args.add("-c")
    args.add_all(options)
    args.add_all(swift_files, before_each = "-primary-file")
    args.add_all(ctx.files.ftls_srcs)
    args.add_all(objects, before_each = "-o")
    ctx.actions.run(
        mnemonic = "SwiftMixedPrimaries",
        executable = frontend,
        inputs = inputs,
        arguments = [args],
        outputs = objects + [primary_cache],
        toolchain = _SWIFT,
    )
    return [
        DefaultInfo(files = depset(objects)),
        OutputGroupInfo(swiftmodule = depset([binary])),
    ]

_primary = rule(
    implementation = _primary_impl,
    attrs = {
        "deps": attr.label_list(providers = [SwiftInfo]),
        "module_name": attr.string(mandatory = True),
        "mixed_imports": attr.string_list(),
        "swift_version": attr.string(mandatory = True, values = ["5", "6"]),
        "ftls_srcs": attr.label_list(mandatory = True, allow_files = [".swift"], allow_empty = False),
        "stock_srcs": attr.label_list(mandatory = True, allow_files = [".swift"], allow_empty = False),
    },
    toolchains = [_TYPE, _SWIFT],
)

def ftls_mixed_library(name, module_name, ftls_srcs, stock_srcs, swift_version, visibility = None, tags = [], deps = [], imports = [], mixed_imports = []):
    """One Linux ARM64 Swift module, with explicit implementation ownership.

    Match swift_version to the original swift_library. The same mode
    governs stock primaries, stock module emission and the FTLS interface.
    List FTLS dependency metadata in imports. For modules imported
    without using any declarations, mixed_imports accepts names checked
    against deps and by the stock module action. Official Swift reads all
    files for type information and emits code only for stock_srcs. The deps
    supply Swift modules to official Swift and propagate to the linker.
    """
    private = ["//visibility:private"]
    internal = tags + ["manual"]
    _native_library(
        name, ftls_srcs, module_name, deps, imports, visibility, tags, False,
        swift_version = swift_version,
        mixed_imports = mixed_imports,
        runtime = True,
        type_checking = "compatible",
    )
    _primary(
        name = name + "_primaries",
        module_name = module_name,
        ftls_srcs = ftls_srcs,
        stock_srcs = stock_srcs,
        swift_version = swift_version,
        mixed_imports = mixed_imports,
        deps = deps,
        visibility = private,
        tags = internal,
    )
    native.filegroup(
        name = name + "_module",
        srcs = [":" + name + "_primaries"],
        output_group = "swiftmodule",
        visibility = private,
        tags = internal,
    )
    cc_library(
        name = name + "_stock_objects",
        srcs = [":" + name + "_primaries"],
        visibility = private,
        tags = internal,
    )
    swift_import(
        name = name,
        module_name = module_name,
        swiftmodule = ":" + name + "_module",
        deps = deps + [":" + name + "_stock_objects", ":" + name + "_objects", Label("//:FTLSRuntime")],
        visibility = visibility,
        tags = tags,
    )
