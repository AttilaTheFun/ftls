# ThreeCore differential fixture

These sources come from [AttilaTheFun/three at 01938ed](https://github.com/AttilaTheFun/three/tree/01938edb365a560c7f764659af3970f3d44bb012/Sources/ThreeCore).
Three and FTLS use the same [Apache 2.0 license](../../LICENSE).

Matrix4.swift is byte-for-byte the original file. RotationSubset.swift
contains lines 3–18, 62–71, 83–96 and 112 through the end of Rotation.swift.
It omits the Foundation import, Euler angles, the Euler initializer and slerp.
The retained vector math and quaternion operations are unchanged.
