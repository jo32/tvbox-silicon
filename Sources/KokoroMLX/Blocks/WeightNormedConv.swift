// Vendored from mlx-audio-swift (MIT, LICENSE.mlx-audio-swift; UPSTREAM.md) at ea001a1. Yingxia change: transposed
// convolutions with kernel = 2 × stride go through `upsampled(_:_:stride:padding:)`.
import Foundation
@preconcurrency import MLX
import MLXNN

public func weightNorm(_ v: MLXArray, _ g: MLXArray, dim: Int = 0) -> MLXArray {
    let rank = v.ndim
    var axes = Array(0..<rank)
    let d = dim < 0 ? dim + rank : dim
    if d >= 0 && d < rank {
        axes.remove(at: d)
    }
    let normV = MLX.sqrt(MLX.sum(v * v, axes: axes, keepDims: true))
    return (v / (normV + 1e-7)) * g
}

public class WeightNormedConv: Module {
    public let stride: Int
    public let padding: Int
    public let dilation: Int
    public let groups: Int
    public let encode: Bool
    public var weight_g: MLXArray
    public var weight_v: MLXArray
    public var bias: MLXArray?

    public enum ConvOp {
        case conv1d
        case convTranspose1d
    }

    public init(
        inChannels: Int,
        outChannels: Int,
        kernelSize: Int,
        stride: Int = 1,
        padding: Int = 1,
        dilation: Int = 1,
        groups: Int = 1,
        bias: Bool = true,
        encode: Bool = false
    ) {
        self.stride = stride
        self.padding = padding
        self.dilation = dilation
        self.groups = groups
        self.encode = encode
        self.weight_g = MLXArray.ones([outChannels, 1, 1])
        self.weight_v = MLXArray.ones([outChannels, kernelSize, inChannels])
        self.bias = bias ? MLXArray.zeros([encode ? inChannels : outChannels]) : nil
    }

    public func callAsFunction(_ x: MLXArray, op: ConvOp = .conv1d) -> MLXArray {
        let weight = weightNorm(weight_v, weight_g, dim: 0)
        let biasVal = bias?.reshaped([1, 1, -1])

        func applyConv(_ input: MLXArray, _ w: MLXArray) -> MLXArray {
            let result: MLXArray
            switch op {
            case .conv1d:
                result = MLX.conv1d(
                    input, w,
                    stride: stride, padding: padding,
                    dilation: dilation, groups: groups
                )
            case .convTranspose1d where dilation == 1 && groups == 1 && w.dim(1) == 2 * stride:
                result = upsampled(input, w, stride: stride, padding: padding)
            case .convTranspose1d:
                result = MLX.convTransposed1d(
                    input, w,
                    stride: stride, padding: padding,
                    dilation: dilation, groups: groups
                )
            }
            if let b = biasVal {
                return result + b
            }
            return result
        }

        if x.shape[x.ndim - 1] == weight.shape[weight.ndim - 1] || groups > 1 {
            return applyConv(x, weight)
        } else {
            return applyConv(x, weight.transposed())
        }
    }
}

/// Yingxia: a transposed convolution whose kernel is twice its stride (Kokoro's upsampling layers), as one matrix
/// multiply and an overlap-add: each input frame's `kernel` outputs land on two consecutive stretches of `stride`
/// samples. MLX instead convolves the zero-stuffed input, unfolding `kernel × input channels` values per output sample:
/// 620 MB for ten seconds of speech, where this needs 50 MB. `x` is [batch, time, in], `w` [out, kernel, in] as
/// `MLX.convTransposed1d` takes them, with the same result.
func upsampled(_ x: MLXArray, _ w: MLXArray, stride: Int, padding: Int) -> MLXArray {
    let (batch, frames) = (x.dim(0), x.dim(1))
    let (outChannels, kernel, inChannels) = (w.dim(0), w.dim(1), w.dim(2))
    // [in, kernel × out]: column j × out + o is tap j of output channel o.
    let taps = w.transposed(2, 1, 0).reshaped([inChannels, kernel * outChannels])
    let y = MLX.matmul(x, taps).reshaped([batch, frames, 2, stride, outChannels])
    let first = y[0..., 0..., 0].reshaped([batch, frames * stride, outChannels])
    let second = y[0..., 0..., 1].reshaped([batch, frames * stride, outChannels])
    let gap = MLXArray.zeros([batch, stride, outChannels], dtype: y.dtype)
    let sum = MLX.concatenated([first, gap], axis: 1) + MLX.concatenated([gap, second], axis: 1)
    return sum[0..., padding ..< ((frames + 1) * stride - padding), 0...]
}
