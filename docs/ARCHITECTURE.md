# Cat Cursor (macOS) 技术架构规划

本文档定义 `Cat Cursor` macOS 原生应用的核心架构、内存与性能预算、Metal 渲染管线、紧致多浮窗模型，以及针对 macOS 平台 3 大工程限制的完整落地方案。

---

## 1. 性能与内存量化预算

### 1.1 分项内存预算（目标常驻：10–15 MB，硬上限：16 MB）

相比全屏透明窗口（16 寸 Retina 单帧 31 MB、三缓冲高达 ~93 MB）或 WebView/Electron 套壳（80–350+ MB），本架构通过**紧致双缓冲浮窗 + GPU SDF + 零重型框架**将常驻物理内存压榨到接近 macOS AppKit 进程理论下限：

| 模块 | 预估占用 | 计算依据与控制手段 |
| :--- | :--- | :--- |
| AppKit + Metal 驱动进程底噪 | ~6.0–8.0 MB | 纯 AppKit（`LSUIElement = true`），零 SwiftUI / Combine / CoreData / WebKit |
| 猫主浮窗 Framebuffer（双缓冲） | ~2.16 MB | 固定紧致窗口 `260×260 pt`（@2x 为 `520×520 px`），`RGBA8` × `maximumDrawableCount = 2` ≈ `2.16 MB` |
| 单通道 SDF 离屏纹理（Pass 1） | **0.125 MB** | `256×256` × `MTLPixelFormat.r16Float`（2 字节/像素）= `128 KB` |
| 光标点 / 语义光标小窗（双缓冲） | ~0.15 MB | `96×96 pt` 紧致透明窗，仅在隐藏原生箭头时按需显示 |
| 椭球与特效共享环形 `MTLBuffer` | ~0.024 MB | 3 槽位环形缓冲（`storageModeShared`），每帧 ≤ 150 椭球 × 约 64 B × 3（零每帧堆分配） |
| 音频缓冲（单猫懒加载 PCM） | ~0.8–1.5 MB | 仅解码当前选中猫咪所需的短音效与循环音；切换外观时立即释放旧缓冲 |
| 可选毛线球浮窗（按需创建） | ~0.13 MB | 仅开启玩具模式时创建紧致窗，收起即销毁释放 |
| **合计常驻（Physical Footprint）** | **~10–15 MB** | **预编译 `.metallib` 后无启动期编译内存尖峰** |

### 1.2 超越参考开源项目 `brocketdesign/cat-cursor` 的 4 项极限优化

在借鉴 [brocketdesign/cat-cursor](https://github.com/brocketdesign/cat-cursor) 优秀架构的同时，本方案明确补齐以下 4 处性能与内存短板：

1. **消除运行时 Shader 编译内存尖峰**：参考项目每次启动调用 `device.makeLibrary(source:)` 现场编译 Metal Shader，触发数十 MB 瞬时内存与启动卡顿。本项目在 `build.sh` 中通过已安装的 `MetalToolchain` 离线预编译生成 `default.metallib`；同时保留 `MTLBinaryArchive` 运行时缓存回退，确保未装组件的机器同样无二次编译开销。
2. **渲染热路径零分配 + 降为双缓冲**：参考项目每帧执行 `device.makeBuffer(bytes: prims, ...)` 新建 GPU 缓冲，且使用 `maximumDrawableCount = 3`。本项目改用预分配的 3 槽位共享环形 `MTLBuffer`（按帧槽位覆写，无堆分配）并将 `CAMetalLayer.maximumDrawableCount` 设为 `2`，立省 **33%** 帧缓冲显存。
3. **全特效合入 Metal 矢量 Pass + 去除 SwiftUI**：参考项目将 bubbles / stars / `Z z` 放在独立 CPU `CALayer`（`FXLayer`）逐帧光栅化，且设置窗依赖 SwiftUI。本项目将橘猫条纹、眼睛、星星、爱心、`Z z`、呼噜波纹、拍击冲击线、点击扩散圈及抖动 `MEOW!` 气泡全部移入 Metal 矢量 Pass，菜单与偏好设置采用纯 AppKit 按需懒加载、关闭即释放。
4. **音频压缩按需解码 + 空闲自动暂停 + 停帧节能**：参考项目使用未压缩 `.wav` 且 `AVAudioPlayer` 字典永久常驻。本项目将原网页内嵌 MP3 转为精简 `.m4a`（AAC 64 kbps），切换外观时释放旧外观缓冲，空闲 1.5s 后自动 `engine.pause()` 防止唤醒 `coreaudiod`，并在锁屏/全屏独占视频时彻底停帧（0 Hz）。

---

## 2. 工程目录蓝图

以下为 `Phase 1` 起逐步落地的代码目录规划（当前 `Phase 0` 仅创建文档）：

```text
cat-cursor/
├── README.md
├── .gitignore
├── build.sh                        # 离线预编译 .metallib、构建 Universal App、签名/打包
├── docs/
│   ├── ARCHITECTURE.md             # 本文件
│   ├── ASSET_SPEC.md               # 唯一来源参数与音频规格
│   └── IMPLEMENTATION_PLAN.md      # 分阶段路线图与验收标准
├── Scripts/
│   └── extract_assets.py           # 从原网页提取 43 段内联音频并调用 afconvert 转 .m4a
├── Shaders/
│   ├── CatSDF.metal                # Pass 1 距离场融合与模糊 + Pass 2 贴纸/本体/阴影合成
│   └── CatVectorFX.metal           # 条纹、眼睛、气泡、星星、Z z、爱心、波纹与毛线球特效
├── Resources/
│   ├── Sounds/                     # 精简 .m4a（首期打入 14 段，预留扩展）
│   └── Info.plist                  # LSUIElement=true, LSMinimumSystemVersion=14.0
├── Sources/
│   ├── App/
│   │   ├── main.swift              # NSApplication 入口与 --logictest/--selftest CLI 参数
│   │   ├── AppDelegate.swift       # 生命周期、菜单栏 NSStatusItem、全局热键、锁屏监听
│   │   └── Preferences.swift       # 持久化配置（外观、光标隐藏开关、音效、音量、缩放）
│   ├── Overlay/
│   │   ├── OverlayCoordinator.swift # 多浮窗统筹、CADisplayLink 动态帧率、跨屏与 DPI 监听
│   │   ├── CatPanel.swift          # 固定尺寸紧致透明 NSPanel + CAMetalLayer 宿主
│   │   ├── PointerOverlay.swift    # 私有 CGS 光标隐藏隔离层 + 96×96 语义光标回显窗
│   │   └── YarnPanel.swift         # 按需创建的独立毛线球浮窗与多屏边界反弹
│   ├── Rig/
│   │   ├── SpeciesConfig.swift     # 动物外观、配色与骨骼比例数据协议（含 5 预留扩展位）
│   │   ├── Clips.swift             # 16 个动作 Clip 关键帧与周期曲线定义
│   │   └── SkeletonSolver.swift    # 3D 骨骼、22° 正交投影、4 腿 2-bone IK、12 节软尾
│   ├── Physics/
│   │   ├── InputMonitor.swift      # 零权限输入采样（鼠标、事件计数、滚轮、打字、音量、菜单）
│   │   ├── Follower.swift          # 追随拉拽、步态滞回、转向弹簧、摇晃识别与闲置休眠状态机
│   │   └── YarnPhysics.swift       # 毛线球 15 节拖尾、阻力、反弹、拍击冲量与遮挡深度计算
│   ├── Renderer/
│   │   ├── MetalContext.swift      # 设备管理、.metallib / MTLBinaryArchive 三级加载
│   │   ├── CatRenderer.swift       # 2-Pass SDF + 矢量 FX 编码、共享环形 MTLBuffer
│   │   └── VectorFXBuilder.swift   # 每帧构建条纹/眼部/气泡/特效 GPU 实例缓冲
│   ├── Audio/
│   │   └── SoundEngine.swift       # AVAudioEngine + 变速音高 + 无缝循环 + 空闲 1.5s 暂停
│   └── Common/
│       └── MathTypes.swift         # SIMD 类型别名与 Swift/Metal 共享结构体对齐定义
└── Tests/
    └── LogicTests.swift            # 无窗口物理状态机、摇晃识别、毛线球与音频配置单测
```

---

## 3. Metal 2-Pass GPU SDF 核心渲染管线

原网页因受限于浏览器 2D Canvas，不得不在 CPU 计算 2D SDF 网格、高斯模糊与 Marching Squares。在 macOS 上用 Metal 重建该管线可达到 **100% 视觉还原且 CPU 降至 < 0.05 ms/帧**：

```mermaid
flowchart LR
    A["CPU: SkeletonSolver\n(22° 投影 / 4 腿 IK / 12 节尾)"] -->|"≤ 150 椭球 (~6 KB)\n共享环形 MTLBuffer"| B["GPU Pass 1: SDF Build\n256×256 R16Float (128 KB)"]
    B -->|"Smooth-Min + 小核可分离平滑"| C["GPU Pass 2: 贴纸与本体合成\nsmoothstep 提取外扩白边/本体/内描边/投影"]
    C --> D["GPU Pass 3: 矢量特效叠加\n条纹/眼睛/MEOW 气泡/星星/Z z/爱心/波纹"]
    D --> E["紧致双缓冲 CAMetalLayer\n260×260 pt (2.16 MB)"]
```

### 3.1 CPU 端数据生成（< 0.05 ms/帧）
- 使用 Swift SIMD（`SIMD2<Float>` / `SIMD3<Float>` / `SIMD4<Float>`）解算 3D 骨骼状态、4 条双骨逆向运动学（2-bone IK）落脚点跨步器以及 12 节尾巴弹簧链。
- 固定俯仰角 `ELEVATION = 22°`（`sin 22° ≈ 0.3746`, `cos 22° ≈ 0.9272`）等距斜正交投影至 2D。
- 将躯干、颈部、颅骨、双耳、四肢与尾巴离散采样为最多 **150 个紧凑椭球结构体**，直接写入预分配的共享环形 `MTLBuffer`（Apple Silicon 统一内存零拷贝）。

### 3.2 GPU Pass 1：单通道距离场融合（128 KB）
- 渲染目标：`256×256` 单通道浮点纹理（`MTLPixelFormat.r16Float`，仅 128 KB），复用常驻，零逐帧分配。
- Compute / Fragment Shader 计算所有 3D 投影椭球的 2D 支撑距离场，执行 **Smooth-Min（Metaball 平滑并集）**，并叠加一次轻量可分离高斯模糊 Pass（可选按缩放比例自适应），精确还原原网页 `Xq()` 的圆润贴纸融合曲线。

### 3.3 GPU Pass 2 & Pass 3：解析抗锯齿合成与矢量特效
- **Pass 2（贴纸与阴影）**：双线性采样 SDF 纹理，利用 `smoothstep` + 屏幕空间导数抗锯齿（`fwidth`）在单 Pass 内同步绘制：
  1. 地面柔和椭圆半影（无需原网页 8–11 层半透明多边形叠加）；
  2. 微弱暗色外晕（确保白色贴纸边在纯白背景下清晰可读）；
  3. **纯白外扩贴纸描边**（阈值 `outline = 3.1`，`#F6F6F3`）；
  4. 猫本体毛色填充与利用深度差提取的内轮廓边缘色（黑猫 `#414141`、橘猫 `#B4520F`）。
- **Pass 3（实例化矢量 FX，全 GPU）**：
  - 橘猫条纹（受猫本体 SDF 遮罩裁剪，沿 3D 法线剔除背面）；
  - 3D 颅骨投影眼睛与晕眩螺旋眼；
  - `stars`（3D 环绕前后分层）、`hearts`、`zzz`、`purr` 呼噜波纹、`impact` 拍击放射线、点击扩散圆环，以及带 3 帧抖动（`boil`）的手绘矢量 **`MEOW!`** 对话气泡。

### 3.4 Shader 编译与三级加载策略
- `build.sh` 自动检测 `xcrun metal`（本机 Xcode 27.3 `MetalToolchain` 已确认 `installed`）：
  - **已安装（默认发布形态）**：离线编译 `Shaders/*.metal` → `.air` → `Resources/default.metallib`；
  - **未安装（降级兼容）**：自动跳过离线编译，将 `.metal` 源码拷入包内 `Resources/Shaders/`。
- 运行时 `MetalContext` 按优先级加载：① 包内预编译 `default.metallib` → ② `~/Library/Caches/<bundle-id>/shaders.metallibcache`（`MTLBinaryArchive`） → ③ 首次运行回退 `device.makeLibrary(source:)` 并序列化归档。

---

## 4. 紧致多浮窗架构与遮挡模型

严禁创建覆盖整屏的透明 `NSWindow`。应用最多同时维护 3 个小尺寸 `NSPanel`（`.borderless` + `.nonactivatingPanel`、`isOpaque = false`、`backgroundColor = .clear`、`hasShadow = false`、`hidesOnDeactivate = false`、`animationBehavior = .none`、`collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]`）：

| 窗口 | 逻辑尺寸 | 层级（`NSWindow.Level`） | 鼠标穿透 | 生命周期与缩放策略 |
| :--- | :--- | :--- | :--- | :--- |
| **`CatPanel`（猫主窗）** | 固定紧致包围盒（基准 `~260×260 pt` × 用户缩放档位） | `2001` | `ignoresMouseEvents = true` | 启用时常驻；仅平移 `frame.origin`。**菜单弹出缩身（0.58x）在 Shader 内部完成，绝不逐帧调用 `setFrame` 重建 Drawable** |
| **`PointerOverlay`（光标点/语义窗）** | `96×96 pt` | `2002` | `ignoresMouseEvents = true` | 仅在开启「隐藏原生箭头」时显示；灰白小圆点与抓取的语义光标共享此窗 |
| **`YarnPanel`（毛线球窗）** | `160×160 pt`（预留 15 节拖尾与白边投影） | `2000` / `2002` 动态 | 仅命中球体半径时接收事件（`hitTest` 返回 `nil` 穿透其余区域） | **按需创建**，用户选择「收起毛线球」时 `orderOut` 并释放窗口与纹理；根据 `yarn.z` 与猫脚底深度动态调用 `order(.above/.below, relativeTo: catWin)` |

---

## 5. macOS 平台 3 大工程限制的完整落地方案

结合开源项目 `brocketdesign/cat-cursor` 的实战验证并补齐其 3 处已知短板，各限制方案如下：

### 限制 1：全局隐藏原生光标（私有 CGS API + 可一键回退）
- **实现机制**（严格隔离在 `Sources/Overlay/PointerOverlay.swift` 单一文件内，并支持条件编译开关 `USE_PRIVATE_CURSOR_API`）：
  1. 运行时通过 `dlopen(nil, RTLD_NOW)` + `dlsym` 解析 `_CGSDefaultConnection`（回退 `CGSMainConnectionID`）与 `CGSSetConnectionProperty`，设置 `"SetsCursorInBackground" = kCFBooleanTrue`；
  2. 调用 `CGDisplayHideCursor(CGMainDisplayID())` 隐藏系统默认箭头；
  3. 使用 `CGCursorIsVisible()` 周期检测（每 ~6 帧），若因切换前台应用被 macOS 拉回则立即 `Show -> Hide` 重新压制；
  4. 遇到 I-beam 文本光标、手型链接、缩放箭头等非默认箭头系统光标时，抓取 `NSCursor.currentSystem.image` 显示在 `PointerOverlay` 上，保留系统光标语义。
- **相比参考开源项目的 3 项改进**：
  1. **菜单栏一键开关**：用户可随时关闭「隐藏原生光标」，切换回 100% 公开 API 的「原生箭头 + 猫咪旁侧伴随」模式（并自动在异常退出/崩溃信号/切换关闭时调用 `CGDisplayShowCursor` 恢复光标）。
  2. **修复硬编码 2x 缩放**：抓取 `NSCursor.image` 生成 `CGImage` 时，读取当前窗口真实 `backingScaleFactor` 替代开源项目写死的 `AffineTransform(scale: 2)`，确保 1x 外接屏与 2x Retina 屏同样锐利。
  3. **缩短语义光标切换延迟**：在 `PointerOverlay` 活跃时提高检测频率（如 `0.05s`），并缓存最近光标签名字典以降低重复纹理上传，配合紧急热键 `Ctrl+Opt+Cmd+C` 随时开关。
- **边界声明**：因使用 3 个未公开 CGS 符号，**不可上架 Mac App Store**；且需在文档中标注未来 macOS 大版本更新后若符号失效将自动降级为伴随模式（`ready == false` 时无崩溃）。

### 限制 2：零权限全局输入监控与分发策略
- **完全放弃 `CGEventTap`**，无需请求「辅助功能（Accessibility）」或「输入监控（Input Monitoring）」权限。零权限输入采集矩阵如下：

| 交互信号 | 采用的免权限公开 API | 频率 / 触发 | 已知局限与应对 |
| :--- | :--- | :--- | :--- |
| 光标坐标 | `NSEvent.mouseLocation` | 每帧（跟随 DisplayLink） | 无局限，全屏实时有效 |
| 鼠标按住状态 | `NSEvent.pressedMouseButtons` | 每帧 | 支持左/右/中键按住（bit 0/1/2） |
| 左/右/中键点击事件 | `CGEventSource.counterForEventType(.combinedSessionState, ...)` | 每帧差值比对 | 低帧率休眠时最多有 1 帧延迟；**但一有鼠标移动即唤醒高帧率** |
| 打字时自动淡出避让 | `CGEventSource.counterForEventType(..., .keyDown)` | 每帧差值比对 | 只读计数不读键码，零隐私风险 |
| 滚轮翻滚触发 `Roll` | `NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel)` + Local Monitor | 事件回调 | macOS 公开免权限 |
| 全局开关快捷键 | Carbon `RegisterEventHotKey`（`Ctrl+Opt+Cmd+C`） | 系统事件 | 无需辅助功能权限 |
| 音量变化触发 `MEOW` | CoreAudio `AudioObjectGetPropertyData`（默认输出 `vmvc` / `mute`） | `0.2s` 慢轮询 | 只读音量数值 |
| 启动 App 进 `Loading` | `NSWorkspace.willLaunchApplicationNotification` / `didLaunch...` | 系统通知 | 零开销 |
| 系统菜单弹出时缩小 | `CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)` 检测层 `101` | `0.2s` 慢轮询 | 只看窗口层级整数，不读标题，无需录屏权限 |

- **分发策略**：开发期使用 ad-hoc 签名（`codesign --sign -`）；正式发布采用 **Developer ID Application 签名 + Apple Notarization（公证）** 独立分发（DMG / Homebrew Cask），绕开 App Store 沙盒限制并消除 Gatekeeper 拦截警告。若未来需要上架 App Store，仅需通过编译开关关闭私有光标隐藏模块即可零改动核心逻辑。

### 限制 3：多显示器、混搭刷新率与动态 DPI
1. **动态 DPI 同步**：监听 `NSWindow.didChangeBackingPropertiesNotification`（并在创建与尺寸变更时校验），即时同步 `CAMetalLayer.contentsScale` 与 `drawableSize`，避免 1x / 2x / 3x 混搭跨屏时发虚或浪费显存。
2. **修复参考项目的混搭刷新率短板**：监听 `NSWindow.didChangeScreenNotification`，当猫主窗跨越 60Hz 外接屏与 120Hz ProMotion 内建屏时，主动 `invalidate()` 并基于新窗口重新获取 `win.displayLink(target:selector:)`，挂入 `RunLoop.main` 的 `.common` 模式（保证菜单弹出期间依然顺滑）。
3. **跨屏边界与毛线球物理**：毛线球 `YarnPhysics` 每帧按球心匹配 `NSScreen.screens` 所在屏幕的 `visibleFrame` 计算四壁弹性反弹（多屏并排时允许球体自然飞入邻屏并按目标屏边界约束）；猫主体在屏幕边缘时保留原网页自然裁剪风格或支持可选边界保护。
4. **自适应可变帧率状态机（能耗优化核心）**：

| 运行状态 | `preferredFrameRateRange` | 触发条件 |
| :--- | :--- | :--- |
| **活跃交互** | `60–120 Hz`（随所在屏上限） | 鼠标移动、点击、拖拽、滚轮、摇晃或毛线球滚动中 |
| **轻度闲置** | `30 Hz` | 静止 `> 1.5s` 且无位移/特效/毛线球运动 |
| **浅睡 / 趴卧** | `15 Hz` | 进入 `lieDown` 或刚入 `sleep`（前 45s） |
| **深睡** | `8 Hz` | `sleep` 持续 `> 45s`（原网页基准本来就只有 `~8.9 FPS`） |
| **彻底停帧** | **`0 Hz`（暂停 DisplayLink）** | 屏幕锁屏/屏保（`com.apple.screenIsLocked`）、显示器休眠、或检测到前台全屏独占应用/视频（可选配置） |

---

## 6. 音频子系统架构

- **框架选型**：`AVAudioEngine` + `AVAudioPlayerNode` + `AVAudioUnitVarispeed`（或等效 `AVAudioUnitTimePitch` / 采样率变速），支持无缝区间循环与单声部音色调节。
- **格式与内存**：所有原始音频由 `Scripts/extract_assets.py` 转码为单声道 AAC `.m4a`（64 kbps），打包总体积约 **150–250 KB**。
- **单外观懒加载**：运行时仅将当前选中猫咪需要的 **14 段**音频（8 段猫专属 + 6 段共用）解码为内存 `AVAudioPCMBuffer`（估算 ~0.8–1.5 MB）；用户切换黑猫/橘猫共享同一套缓冲仅变更 `rate`（`1.06` / `0.88`）；未来切换至其他物种时立即释放旧物种缓冲。
- **防硬件常驻唤醒**：通过定时器检测，若超过 **1.5 秒** 无音频播放且无循环音（`purr`/`roll`/`sleep`）活跃，自动调用 `audioEngine.pause()`，防止 `coreaudiod` 持续耗电；下次播放时即时恢复。

---

## 7. 隐私与安全合规声明

- **完全离线运行**：应用运行期发起 **0 次**网络请求，无遥测、无埋点、无自动更新拉取。
- **零敏感权限**：不请求辅助功能、输入监控、屏幕录制、麦克风或完全磁盘访问权限。
- **数据最小化**：仅在 `~/Library/Application Support/Cat Cursor/` 或 `UserDefaults` 存储用户外观、音量、缩放、光标隐藏开关等偏好配置。
