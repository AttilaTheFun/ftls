import Foundation
import ShakerScene

#if !SCENE_CONTROL
@_cdecl("family_string")
public func string(_ dst: UnsafeMutableRawPointer, _ bytes: UnsafePointer<UInt8>, _ count: Int) {
    precondition((0...1024).contains(count))
    let value = String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    dst.initializeMemory(as: String.self, repeating: value, count: 1)
}
#endif

// Test only. Read the entire SDK value while the caller owns it.
@_cdecl("sceneJSON")
public func sceneJSON(_ address: UnsafeRawPointer?, _ destination: UnsafeMutablePointer<UInt8>, _ capacity: Int) -> Int {
    #if SCENE_CONTROL
    let scene = makeScene()
    #else
    let scene = address!.assumingMemoryBound(to: Scene.self).pointee
    #endif
    guard let data = try? JSONEncoder().encode(scene), data.count <= capacity,
          let decoded = try? JSONDecoder().decode(Scene.self, from: data), decoded == scene else { return -1 }
    data.copyBytes(to: destination, count: data.count)
    return data.count
}
