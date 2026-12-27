"""Keep FTLS's bootstrap dependencies separate from the application's lockfile."""

load("@rules_swift_package_manager//:extensions.bzl", _swift_deps = "swift_deps")

swift_deps = _swift_deps
