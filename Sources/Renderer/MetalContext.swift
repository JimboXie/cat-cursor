import Foundation
import Metal

/// Metal 设备与管线三级加载器：
/// 1. 优先加载包内离线预编译 `default.metallib`（零运行时编译内存峰值）
/// 2. 次选本地 `MTLBinaryArchive` 缓存
/// 3. 兜底回退源码编译并写入缓存
final class MetalContext {
    static let shared = MetalContext()

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let library: MTLLibrary

    let psoBuildParts: MTLComputePipelineState
    let psoBlurH: MTLComputePipelineState
    let psoBlurV: MTLComputePipelineState
    let psoMergeTail: MTLComputePipelineState

    let psoShadow: MTLRenderPipelineState
    let psoBody: MTLRenderPipelineState
    let psoVectorFX: MTLRenderPipelineState
    let psoRim: MTLRenderPipelineState

    private init() {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue() else {
            fatalError("当前设备不支持 Metal")
        }
        let lib = Self.loadLibrary(device: dev)
        self.device = dev
        self.commandQueue = queue
        self.library = lib

        func makeCompute(_ name: String) -> MTLComputePipelineState {
            guard let fn = lib.makeFunction(name: name) else {
                fatalError("找不到 Metal Compute 函数: \(name)")
            }
            do {
                return try dev.makeComputePipelineState(function: fn)
            } catch {
                fatalError("创建 Compute 管线失败 (\(name)): \(error)")
            }
        }

        func makeRender(vs: String, fs: String, blend: Bool) -> MTLRenderPipelineState {
            guard let vFn = lib.makeFunction(name: vs),
                  let fFn = lib.makeFunction(name: fs) else {
                fatalError("找不到 Metal Render 函数: \(vs) / \(fs)")
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vFn
            desc.fragmentFunction = fFn
            let att = desc.colorAttachments[0]!
            att.pixelFormat = .bgra8Unorm
            if blend {
                // 预乘 Alpha 混合
                att.isBlendingEnabled = true
                att.rgbBlendOperation = .add
                att.alphaBlendOperation = .add
                att.sourceRGBBlendFactor = .one
                att.destinationRGBBlendFactor = .oneMinusSourceAlpha
                att.sourceAlphaBlendFactor = .one
                att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            } else {
                att.isBlendingEnabled = false
            }
            do {
                return try dev.makeRenderPipelineState(descriptor: desc)
            } catch {
                fatalError("创建 Render 管线失败 (\(vs)/\(fs)): \(error)")
            }
        }

        self.psoBuildParts = makeCompute("sdf_build_parts")
        self.psoBlurH = makeCompute("sdf_blur_h")
        self.psoBlurV = makeCompute("sdf_blur_v")
        self.psoMergeTail = makeCompute("sdf_merge_tail")

        self.psoShadow = makeRender(vs: "cat_composite_vs", fs: "cat_shadow_fs", blend: false)
        self.psoBody = makeRender(vs: "cat_composite_vs", fs: "cat_body_fs", blend: true)
        self.psoVectorFX = makeRender(vs: "vector_fx_vs", fs: "vector_fx_fs", blend: true)
        self.psoRim = makeRender(vs: "cat_composite_vs", fs: "cat_rim_fs", blend: true)
    }

    private static func loadLibrary(device: MTLDevice) -> MTLLibrary {
        // 1. 离线预编译 default.metallib（最优路径）
        if let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
           let lib = try? device.makeLibrary(URL: url) {
            return lib
        }
        // 2. 尝试打包的 .metal 源码回退（若在未安装 MetalToolchain 的环境构建）
        if let shaderDir = Bundle.main.resourceURL?.appendingPathComponent("Shaders"),
           let files = try? FileManager.default.contentsOfDirectory(at: shaderDir, includingPropertiesForKeys: nil) {
            let metalFiles = files.filter { $0.pathExtension == "metal" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            if !metalFiles.isEmpty {
                let merged = metalFiles.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
                if let lib = try? device.makeLibrary(source: merged, options: nil) {
                    return lib
                }
            }
        }
        // 3. 系统默认库兜底
        if let lib = device.makeDefaultLibrary() {
            return lib
        }
        fatalError("无法加载任何 Metal Shader 库（default.metallib 与回退源码均不可用）")
    }
}
