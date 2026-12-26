# Cat Cursor (macOS) 技术架构文档

本文档描述 `Cat Cursor` macOS 原生应用的核心架构、内存与性能预算、Metal 3-Compute-Pass 渲染管线、按需紧致多浮窗模型，以及针对 macOS 平台 3 大工程边界的设计方案。

---

## 1. 设计目标与资源预算

相比全屏透明窗口（高分辨率 Retina 单帧可达数十 MB）或浏览器/Electron 方案（80–350+ MB），本项目通过**纯 AppKit + 紧致按需浮窗 + 3-Compute-Pass Metal SDF + 懒加载单声道音频**将常驻占用压低至接近 macOS AppKit + Metal + CoreAudio 系统框架底噪。

| 模块 | 设计控制手段 |
| :--- | :--- |
| 进程底噪 | 纯 Swift 5 + 纯 AppKit（`LSUIElement = true`），零 SwiftUI / Combine / CoreData / WebKit |
| 猫主浮窗 Framebuffer | 固定紧致窗口 `260×260 pt`（随缩放自适应），`CAMetalLayer.maximumDrawableCount = 2`；暂停/全屏/锁屏及副屏闲置超 10s 后彻底销毁释放 IOSurface |
| SDF 离屏纹理 | `160×160` 私有存储纹理：`texA`（`rgba16Float`）、`texOut`（`rg16Float`）、`texRim`（`r8Unorm`）；暂停时连同共享上传缓冲一并标为 `.empty` |
| 共享环形 `MTLBuffer` | 预分配 2 槽共享上传缓冲（`storageModeShared`）+ `RenderSlotPool`（`OSAllocatedUnfairLock`）零每帧堆分配 |
| 光标点 / 语义光标小窗 | `96×96 pt` 紧致透明浮窗，仅在启用「隐藏原生箭头」时按需创建，恢复时销毁 `contentView` |
| 音频子系统 | `22.05kHz` 单声道 PCM 懒加载（直连 `mainMixerNode`）；按需 `fadeTimer` 淡变完即 `0Hz` 挂起，`DispatchWorkItem` 三段式 `1.5s` `pause()`、`10s` `stop()`、`25s` 彻底 `teardownEngine`；路由变更校验来源引擎后立即 teardown |
| 毛线球浮窗 | 仅投放毛线球时按需创建，`dismiss()` 时清空 `contentView` 彻底释放 |

---

## 2. 工程目录结构

```text
cat-cursor/
├── README.md
├── .gitignore
├── build.sh                                # 离线预编译 default.metallib、Universal 构建、签名公证与 DMG
├── docs/
│   ├── ARCHITECTURE.md                     # 本文件
│   ├── ASSET_SPEC.md                       # 视觉参数、16 动作规格与 14 段音频清单
│   └── IMPLEMENTATION_PLAN.md              # 阶段实施记录与回归验收标准
├── Scripts/
│   └── extract_assets.py                   # 本地音频转码（afconvert AAC 64kbps）与 manifest 校验工具
├── Shaders/
│   ├── CatSharedTypes.h                    # Swift/Metal 共享结构体唯一定义
│   ├── CatSDF.metal                        # 3-Compute-Pass SDF 融合卷积、阴影、本体与内轮廓合成
│   └── CatVectorFX.metal                   # 条纹裁剪、五官与前后景矢量特效着色器
├── Resources/
│   ├── AppIcon.icns                        # 10 尺寸 macOS 应用图标
│   ├── Info.plist                          # LSUIElement=true, LSMinimumSystemVersion=14.0
│   └── Sounds/                             # 14 段 .m4a 音效与 manifest.json
├── Sources/
│   ├── App/
│   │   ├── main.swift                      # 应用启动与 CLI 诊断入口
│   │   ├── AppDelegate.swift               # 菜单栏图标、4 项右击菜单、全局快捷键与防双开
│   │   ├── CatAvatarRenderer.swift         # 无状态离屏小猫头像渲染辅助
│   │   ├── Preferences.swift               # OSAllocatedUnfairLock 偏好存储与滑块防抖接口
│   │   ├── DiagnosticsRunner.swift         # 离线视觉导图、静态头像预渲染与 62 项自动化回归测试
│   │   └── Settings/
│   │       ├── SettingsWindowController.swift      # 设置面板主控制器、按 Tab 懒加载与试听令牌
│   │       ├── SettingsWindowController+Tabs.swift # 通用/外观/音效/关于四页视图构造
│   │       ├── CatPreviewView.swift                # 独立 1 槽 Metal 实时预览画布
│   │       └── SettingsUIKit.swift                 # 动态深浅色色表、三态主题开关与控件工厂
│   ├── Audio/
│   │   ├── SoundEngine.swift               # 22.05kHz 单声道懒加载与三段式休眠/teardown 引擎
│   │   └── SystemVolumeWatcher.swift       # CoreAudio C 函数指针监听器（异步启停零泄漏）
│   ├── Common/
│   │   ├── MathTypes.swift                 # SIMD 类型别名与 Metal 共享结构体
│   │   └── SharedTypes.swift               # 层级常量、音频快照、特效结构、单位圆 LUT 与弱代理
│   ├── Overlay/
│   │   ├── OverlayWindowLevel.swift        # 层级模块占位说明（常量已下沉 Common/SharedTypes.swift）
│   │   ├── OverlayPanelBase.swift          # 无边框穿透透明浮窗基类
│   │   ├── CatPanel.swift                  # 紧致猫主浮窗
│   │   ├── YarnPanel.swift                 # 按需毛线球浮窗
│   │   ├── ScreenPanelManager.swift        # 多屏元数据缓存与按需懒建/10s 闲置销毁面板管理器
│   │   ├── WindowStateProbe.swift          # 零桥接 WindowServer 探针（Int32 层级检测与刘海屏容差）
│   │   ├── PointerOverlay.swift            # 私有 CGS 光标隐藏退避与语义光标回显小窗
│   │   └── OverlayCoordinator.swift        # 总调度器、±14pt 死区、0.3s 滞回降档与 5Hz 深睡
│   ├── Physics/
│   │   ├── Follower.swift                  # 16 动作状态机、拍爪叠加层、摇晃识别与渐进追回
│   │   ├── ShakeDetector.swift             # 轻/重往复摇晃折返识别器
│   │   ├── InputMonitor.swift              # 零权限输入监听（按需 .mouseMoved 与全屏摘除）
│   │   └── YarnPhysics.swift               # 毛线球重力、弹性反弹与 15 节拖尾物理
│   ├── Renderer/
│   │   ├── MetalContext.swift              # 设备、预编译 .metallib 与源码拼接回退加载器
│   │   ├── CatRenderer.swift               # 3-Compute-Pass 渲染器、.empty 回收与静态离屏导出
│   │   └── VectorFXBuilder.swift           # 星星、Z z、爱心、呼噜波纹、拍击线与气泡构建
│   └── Rig/
│       ├── SpeciesConfig.swift             # 黑猫 / 橘猫配色与骨骼维度配置
│       ├── Pose.swift                      # 骨骼姿态数据结构与插值
│       ├── Clips.swift                     # 16 个动作关键帧（连续扁平数组存储）与精确 legCycle
│       ├── SkeletonSolver.swift            # 3D 骨骼、双骨 IK、12 节软尾与严格特征值阴影
│       ├── SkeletonSolver+Stripes.swift    # 橘猫虎斑条纹丝带构建
│       └── SkeletonSolver+Face.swift       # 颅骨投影五官、加载圈与矢量三角化
└── docs/
```

---

## 3. Metal 3-Compute-Pass GPU SDF 管线

```mermaid
flowchart LR
    A["CPU: SkeletonSolver\n(22° 斜正交投影 / 4 腿 2-bone IK / 12 节尾)"] -->|"共享环形 MTLBuffer\n(≤ 150 椭球 / ≤ 200 线段)"| B["Compute 1: sdf_precompute_supports\n预计算线段支撑表"]
    B --> C["Compute 2: sdf_build_parts\n160×160 R/G/B/A 距离场 + 内轮廓"]
    C --> D["Compute 3: sdf_postprocess_fused\n16×16 线程组融合平滑卷积（含虚拟边界映射）"]
    D --> E["Render Pass: 紧致 AABB Quad\n阴影 → 后景特效 → 白边本体 → 裁剪条纹 → 五官 → 内描边 → 前景特效"]
```

- **串行依赖与内存屏障**：3 个 Compute Kernel 编码于同一串行 `MTLComputeCommandEncoder`，由 Metal 驱动自动维护缓冲与纹理依赖；`sdf_postprocess_fused` 采用完整 `16×16` 线程组派发并将虚拟边界坐标钳制回有效上层 tile，消除未初始化共享内存风险与边界偏移误差。
- **紧凑顶点布局**：`VectorVertex` 严格 16 字节对齐（`float2 pos` + `uchar4 color` + `uint flags`），4 组顶点缓冲统一打包入单个共享环形 `MTLBuffer`。
- **Shader 加载策略**：`build.sh` 在检测到 `xcrun metal` 时离线预编译 `Resources/default.metallib`；未检测到工具链时打包 `Shaders/*.metal` 与 `Shaders/CatSharedTypes.h`，运行时通过 `MetalContext.buildFallbackSource` 拼接编译。
- **静态离屏导出**：`CatRenderer.renderToCGImage` 为纯静态无状态方法，使用局部临时纹理与缓冲并在完成后显式标记 `.empty`，确保菜单栏与关于页渲染不会提前激活 `CatRenderer.shared`。

---

## 4. 按需紧致多浮窗与死区减负

所有浮窗继承自 `OverlayPanelBase`（无边框、非激活、透明背景、无阴影、全空间置顶）：

| 窗口 | 基准逻辑尺寸 | 层级 | 鼠标穿透与生命周期 |
| :--- | :--- | :--- | :--- |
| **`CatPanel`** | `260×260 pt`（随缩放自适应） | `2001` | 恒穿透；活跃态仅在当前屏按需创建，**±14pt 滞回死区**配合 GPU `compensatedViewScale` 反向补偿，显著降低 `setFrameOrigin` IPC；非活跃副屏 10s 后彻底销毁释放 IOSurface |
| **`PointerOverlay`** | `96×96 pt` | `2002` | 恒穿透；仅隐藏原生箭头时按需显示，±20pt 滞回死区；语义光标按真实 `backingScaleFactor` 抓图，限频 `65ms` 且高速移动 `>350pt/s` 暂缓，字典缓存上限 `24` |
| **`YarnPanel`** | `180 pt` 起（随缩放自适应至 `~324 pt`） | `2001` | 仅命中球体区域接收拖动；`dismiss()` 时立即清空 `contentView` |

---

## 5. macOS 平台 3 大工程边界方案

### 5.1 全局隐藏原生光标（私有 CGS API + 可一键关闭回退）
- 集中封装在 `Sources/Overlay/PointerOverlay.swift`，通过 `dlopen` / `dlsym` 动态解析 `_CGSDefaultConnection`（回退 `CGSMainConnectionID`）与 `CGSSetConnectionProperty` 设置 `"SetsCursorInBackground"`；
- 缓存 `mainDisplayID` 并执行 `1.5s` 时间节流与 `5s / 4 次` 退避，避免与第三方应用抢占光标引发闪烁；
- 打字全透明隐藏时跳过定位与语义抓取；退出及捕获 `SIGTERM` / `SIGINT` 时确保调用 `SystemPointer.show()` 恢复原生箭头。

### 5.2 零权限全局输入监控
- 不使用 `CGEventTap`，无需辅助功能或输入监控权限，也不读取键盘按键内容；
- `InputMonitor` 将点击/滚轮常驻监听与按需 `.mouseMoved` 唤醒监听分离，高刷活跃期关闭全局 `.mouseMoved` 降低高频上下文切换；进入全屏暂停态时摘除全部事件监听；
- `WindowStateProbe` 严格使用 `Int32` + `.sInt32Type` 解析 `kCGWindowLayer`，兼容刘海屏高度容差 `≤ 44pt`；
- `SystemVolumeWatcher` 采用 C 函数指针 `AudioObjectAdd/RemovePropertyListener` 与 `OSAllocatedUnfairLock` 全局弱引用令牌表，`stop()` 全异步派发 `Remove`，避免 Swift Block 泄漏与主线程 CoreAudio IPC。

### 5.3 多显示器、自适应帧率与防阻塞保护
- 跨屏时刷新 `activeScreenInfo` 元数据并 `60ms` 异步防抖重绑 `CADisplayLink`；
- 帧率阶梯：活跃交互 `60–120 Hz` → 轻度闲置 `20 Hz` → 浅睡/趴卧 `10 Hz` → **深睡 `5 Hz`**（进入 `lowRateTimer` 前设置 `0.3s` 滞回防乒乓震荡，并调用 `shrinkToBaseline()` 收缩顶点缓冲）→ 打字全透明稳态 `2 Hz` → 锁屏/息屏/全屏 `0 Hz`；
- 物理 `dt` 与动画 `animDt` 解耦，保证低频 `5 Hz` 深睡呼吸节奏真实平滑；
- 所有 `CAMetalLayer` 设置 `allowsNextDrawableTimeout = true`（超时返回 `nil`，避免 GPU 繁忙时主线程无限等待）。

---

## 6. 并发安全与隐私声明

- **锁规范**：`Preferences`、`RenderSlotPool`、`CatRenderer` 回收状态、`SystemVolumeWatcher` 注册表、`InputMonitor`、`CatPanel` 与 `CatPreviewMetalView` 均统一使用 `OSAllocatedUnfairLock`，杜绝直接对 Swift `var os_unfair_lock` 取址的风险。
- **完全离线**：运行期零网络请求、零遥测、零敏感权限，偏好设置仅保存于 `UserDefaults`。
