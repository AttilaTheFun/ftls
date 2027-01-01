import ShakerMaterials
public func coat(_ source: Material, _ amount: Float) -> Material {
    source.applying(.varnish, amount: amount)
}
