import Foundation
import Metal

/// Metal 设备与管线三级加载器：
/// 1. 优先加载包内离线预编译 `default.metallib`（零运行时编译内存峰值）
/// 2. 次选读取打包的 `Shaders/*.h` 与 `*.metal` 合并去重后源码编译
/// 3. 最后尝试系统默认库兜底
final class MetalContext {
    static let shared = MetalContext()

    let device: MTLDevice
    let commandQueue: MTLCommandQueue

    let psoPrecomputeSupports: MTLComputePipelineState
    let psoBuildParts: MTLComputePipelineState
    let psoPostprocessFused: MTLComputePipelineState

    let psoShadow: MTLRenderPipelineState
    let psoBody: MTLRenderPipelineState
    let psoVectorFX: MTLRenderPipelineState
    let psoVectorFXPlain: MTLRenderPipelineState
    let psoRim: MTLRenderPipelineState

    private init() {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue() else {
            fatalError("当前设备不支持 Metal")
        }
        let lib = Self.loadLibrary(device: dev)
        self.device = dev
        self.commandQueue = queue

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
            guard let att = desc.colorAttachments[0] else {
                fatalError("无法获取 RenderPipeline colorAttachment[0]")
            }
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

        self.psoPrecomputeSupports = makeCompute("sdf_precompute_supports")
        self.psoBuildParts = makeCompute("sdf_build_parts")
        self.psoPostprocessFused = makeCompute("sdf_postprocess_fused")

        self.psoShadow = makeRender(vs: "cat_shadow_vs", fs: "cat_shadow_fs", blend: true)
        self.psoBody = makeRender(vs: "cat_body_vs", fs: "cat_body_fs", blend: true)
        self.psoVectorFX = makeRender(vs: "vector_fx_vs", fs: "vector_fx_fs", blend: true)
        self.psoVectorFXPlain = makeRender(vs: "vector_fx_plain_vs", fs: "vector_fx_plain_fs", blend: true)
        self.psoRim = makeRender(vs: "cat_body_vs", fs: "cat_rim_fs", blend: true)
    }

    /// 合并 `.h` 与 `.metal` 源码并剔除重复 `#include` / `using namespace`，供无 `default.metallib` 环境回退编译与测试校验
    static func buildFallbackSource(from shaderDir: URL) -> String? {
        guard let files = try? FileManager.default.contentsOfDirectory(at: shaderDir, includingPropertiesForKeys: nil) else {
            return nil
        }
        let headerFiles = files.filter { $0.pathExtension == "h" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let metalFiles = files.filter { $0.pathExtension == "metal" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !metalFiles.isEmpty else { return nil }

        var parts: [String] = ["#include <metal_stdlib>", "using namespace metal;"]
        for url in headerFiles {
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                parts.append(text)
            }
        }
        for url in metalFiles {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let filtered = text
                .split(separator: "\n", omittingEmptySubsequences: false)
                .filter { line in
                    let t = line.trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix("#include \"") { return false }
                    if t == "#include <metal_stdlib>" { return false }
                    if t == "using namespace metal;" { return false }
                    return true
                }
                .joined(separator: "\n")
            parts.append(filtered)
        }
        return parts.joined(separator: "\n")
    }

    private static func loadLibrary(device: MTLDevice) -> MTLLibrary {
        if let url = Bundle.main.url(forResource: "default", withExtension: "metallib") {
            do {
                return try device.makeLibrary(URL: url)
            } catch {
                fputs("[CatCursor] default.metallib 加载失败，尝试源码回退: \(error)\n", stderr)
            }
        }
        if let shaderDir = Bundle.main.resourceURL?.appendingPathComponent("Shaders"),
           let merged = buildFallbackSource(from: shaderDir) {
            do {
                return try device.makeLibrary(source: merged, options: nil)
            } catch {
                fputs("[CatCursor] Shaders 源码回退编译失败: \(error)\n", stderr)
            }
        }
        if let lib = device.makeDefaultLibrary() {
            return lib
        }
        fatalError("无法加载任何 Metal Shader 库（default.metallib 与回退源码均不可用）")
    }
}
