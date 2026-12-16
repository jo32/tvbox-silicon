// Vendored from mlx-audio-swift (MIT, LICENSE.mlx-audio-swift; UPSTREAM.md) at ea001a1, unchanged.
import Foundation
@preconcurrency import MLX
import MLXNN

public class LinearNorm: Module {
    @ModuleInfo(key: "linear_layer") public var linearLayer: Linear

    public init(inDim: Int, outDim: Int) {
        _linearLayer = ModuleInfo(wrappedValue: Linear(inDim, outDim), key: "linear_layer")
    }

    public func callAsFunction(_ x: MLXArray) -> MLXArray {
        linearLayer(x)
    }
}
