"""FTLS execution tool and target ABI selection."""

FTLSFlagInfo = provider(fields = {"value": "Configured Boolean value."})

def _flag_impl(ctx):
    return [FTLSFlagInfo(value = ctx.build_setting_value)]

ftls_enabled = rule(
    implementation = _flag_impl,
    build_setting = config.bool(flag = True),
)

def _toolchain_impl(ctx):
    return [platform_common.ToolchainInfo(
        compiler = ctx.attr.compiler[DefaultInfo].files_to_run,
        triple = ctx.attr.triple,
    )]

ftls_toolchain = rule(
    implementation = _toolchain_impl,
    attrs = {
        "compiler": attr.label(executable = True, cfg = "exec", mandatory = True),
        "triple": attr.string(mandatory = True),
    },
)
