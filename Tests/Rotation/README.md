# Rotation fixture

[Rotation.swift](https://github.com/AttilaTheFun/three/blob/01938edb365a560c7f764659af3970f3d44bb012/Sources/ThreeCore/Rotation.swift)
is an unchanged copy from Three at 01938ed, licensed under the same
[Apache 2.0 license](../../LICENSE). Compile it with ThreeCore/Matrix4.swift.
The separate ThreeCore/RotationSubset.swift omits Euler and slerp and
allows standalone Wasm execution without external math functions.

## Rounding check

On Nimbus Linux ARM64 the largest observed absolute difference from
Swift -Onone was 8.940696716308594e-8. In the ZXY rotation case,
`rotationProbe(2, 0.25, 9)` reads the z component after slerp. Its dot
product is 0.25788596272468567. The Node 18 host computes acos in Double
and rounds to Float on return, giving 1.3099628686904907. Swift's native
Float acos returned 1.3099627494812012. Substituting just this one value
at the Wasm import changed the result from 0.2751930356025696 to
0.2751929461956024, exactly matching native Swift.

The official Swift 6.4.2 wasm32-unknown-wasip1 SDK running in WasmKit
also returned 0.2751929461956024 on that case. Across 1,530 rotation
samples, 182 Node-hosted FTLS results and 164 Swift WASI results differed
from Swift Linux at Float precision. Node and WASI differed on 78 samples.
This experiment identifies the largest discrepancy only.

Reproduce with the Wasm build in the main README and the following host.

```js
const bytes = require("fs").readFileSync("/tmp/Rotation.wasm")
const probe = acosf => {
    const env = {sinf: Math.sin, cosf: Math.cos, asinf: Math.asin, atan2f: Math.atan2, acosf}
    return new WebAssembly.Instance(new WebAssembly.Module(bytes), {env}).exports.rotationProbe(2, 0.25, 9)
}
console.log(probe(Math.acos))
console.log(probe(x => x === 0.25788596272468567 ? 1.3099627494812012 : Math.acos(x)))
```

For the Swift comparison build a main.swift that prints
`Double(rotationProbe(2, 0.25, 9))` alongside Matrix4.swift, Rotation.swift
and EulerProbes.swift for the native host and with the matching
[Swift Wasm SDK](https://www.swift.org/documentation/articles/wasm-getting-started.html).
Use the default optimization level.
