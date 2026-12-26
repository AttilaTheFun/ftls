# FTLS · Faster Than Light Swift

FTLS is an experimental Swift compiler written in Swift. The name and direct
code generation approach pay homage to [Faster Than Light Compiler
(FTLC)](https://github.com/rysana-os/ftlc). FTLS is a separate project.

The goal is fast feedback while developers and agents edit large Swift
applications. Our first milestone is to compile a numeric subset of Swift
to runnable WebAssembly in memory, with a library and a thin CLI sharing the
same pipeline. See [Progress](Progress.md) for implementation status.
