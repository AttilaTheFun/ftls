# Geometry fixtures

These excerpts use the [Three source at 01938ed](https://github.com/AttilaTheFun/three/tree/01938edb365a560c7f764659af3970f3d44bb012/Sources/ThreeCore)
under [Apache 2.0](../../LICENSE). Vertex is lines 5–18 of Geometry.swift.
Ray is lines 1–8 of Raycaster.swift. Both declarations are unchanged.

The bounds method is Raycaster.swift lines 64–79 with the private access
modifier removed. BoundsQuery and GeometryData supply just the four
stored properties it reads. The production Raycaster also depends on
actor-isolated classes, scene traversal, arrays and dynamic casts. FTLS
cannot compile those parts yet.

The benchmark compares the same Swift fixtures with the official compiler
for parallel, oblique and degenerate rays, clipped ranges, default and
explicit UV coordinates, lazy optional fallback and frozen loop bounds.
The last two probes would trap or return the wrong answer if the right
operand ran eagerly or a loop reread a mutated upper bound.

The triangle probe uses the intersection math from Raycaster.swift
lines 90–112. It substitutes two fixed triangles for mesh indexing,
omits material culling and replaces UV lookups with three fixed vectors.
A degenerate triangle precedes the valid one. The guard conditions
exercise early continues, distance clipping, misses and edge hits.
Tests compare the hit distance and both interpolated coordinates with
the same source compiled by Swift. A separate probe checks nested range
and while loops with both break and continue. Visit counters bound the
range loops even if a future compiler skips an increment.
