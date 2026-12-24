@preconcurrency import CoreImage

enum ChromaKeyKernel {
    /// Fades out pixels close to the key color, with a narrow soft edge so outlines are not jagged.
    /// The result is premultiplied, as Core Image expects; otherwise the key color shines through.
    static let kernel: CIColorKernel? = {
        CIColorKernel(source: """
            kernel vec4 chromaKey(__sample s, vec3 targetColor, float threshold) {
                float dist = distance(unpremultiply(s).rgb, targetColor);
                return s * smoothstep(threshold, threshold * 1.2 + 0.001, dist);
            }
            """)
    }()

    /// - Parameters:
    ///   - targetColor: RGB color to remove (each component 0.0-1.0)
    ///   - threshold: Sensitivity (0.0-1.0)
    /// - Returns: Keyed image with transparent background, or original if kernel unavailable
    static func apply(
        to image: CIImage,
        targetColor: SIMD3<Float>,
        threshold: Float
    ) -> CIImage {
        guard let kernel = kernel else {
            AppLogger.general.warning("ChromaKeyKernel: CIColorKernel not available")
            return image
        }

        let colorVector = CIVector(x: CGFloat(targetColor.x), y: CGFloat(targetColor.y), z: CGFloat(targetColor.z))

        return kernel.apply(
            extent: image.extent,
            arguments: [image, colorVector, threshold]
        ) ?? image
    }
}
