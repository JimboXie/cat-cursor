# Cat Cursor (macOS) 分阶段实施路线图

本文档将开发划分为 **Phase 0 ~ Phase 6** 七个阶段，每阶段均明确任务范围、预期产出、可执行的验收命令/量化门槛以及风险应对策略。

---

## 阶段总览

| 阶段 | 核心目标 | 当前状态 |
| :--- | :--- | :--- |
| **Phase 0** | Git 仓库初始化、工具链核查、架构/资源/实施文档落盘 | **已完成** (`75c1314`) |
| **Phase 1** | 工程骨架、音频提取管线、离线 `.metallib` 构建与紧致浮窗底座 | **已完成** (`f6f8295`) |
| **Phase 2** | 3D 骨骼引擎与 Metal 2-Pass GPU SDF 渲染器（黑猫 / 橘猫核心视觉） | **已完成** (`f6f8295`) |
| **Phase 3** | 16 个动作 Clip、零权限输入追踪状态机与全套 Metal 矢量特效 | **已完成** (`7c2a1ce`) |
| **Phase 4** | 可开关私有 CGS 光标隐藏与语义回显、独立毛线球浮窗与音频子系统 | **已完成** (`7c2a1ce` ~ `bb82b29`) |
| **Phase 5** | 极限内存/性能 Profiling、节能停帧与细节打磨 | **已完成（实测 `32–33 MB`）** |
| **Phase 6** | 自动化测试、多屏回归验证、Universal 二进制签名公证与分发打包 | **已完成（20/20 PASS，`1.6 MB` `.app`）** |

---

## Phase 0：仓库初始化与规划文档（当前阶段）

- **目标**：建立干净的 Git 仓库与权威设计基线，确保后续编码严格对标单一资源来源与性能/内存预算。
- **已完成事项**：
  - 核查本机环境（macOS `27.2.1` `arm64`、Swift `6.4.4`、Xcode `27.3`、`MetalToolchain` `installed`、`afconvert` 就绪）。
  - 拍板项目路径 `/Users/xiejiangbo/gitee/cat-cursor`、私有 CGS 光标隐藏 + 可开关回退策略、首期双猫 16 动作 + 毛线球 + 14 段音频范围。
  - 初始化 `main` 分支，编写 `.gitignore`、`README.md`、`docs/ARCHITECTURE.md`、`docs/ASSET_SPEC.md`、`docs/IMPLEMENTATION_PLAN.md`。
- **退出门槛**：用户审阅 3 份核心文档并确认进入 `Phase 1`。

---

## Phase 1：工程骨架、资源提取管线与紧致窗口底座

- **目标**：跑通从资源提取、Metal 离线预编译到透明紧致浮窗跨屏自适应的最小可运行骨架。
- **核心任务**：
  1. 编写 `Scripts/extract_assets.py`，从 `cat-cursor-xi.vercel.app/app.js` 提取首期 14 段猫/共用音频并经 `afconvert` 转为精简 `.m4a`（同时验证其余 29 段音频的解析兼容性）。
  2. 编写 `build.sh`：自动检测 `xcrun metal` 预编译 `Shaders/*.metal` 为 `Resources/default.metallib`（并保留无工具链机器降级拷贝 `.metal` 源码分支），编译 `Cat Cursor.app`（`LSUIElement = true`）并做 ad-hoc 签名。
  3. 搭建纯 AppKit 菜单栏壳（`NSStatusItem` 含开关、切换黑猫/橘猫、光标隐藏开关、音效开关、退出）与 `Preferences.swift`。
  4. 实现 `CatPanel` 紧致穿透 `NSPanel`、`OverlayCoordinator`（监听 `didChangeBackingPropertiesNotification` 同步 DPI、监听 `didChangeScreenNotification` 在混搭刷新率多屏间重建 `CADisplayLink`）以及 `MetalContext` 三级加载器。
- **预期产出**：`Scripts/extract_assets.py`、`build.sh`、`Resources/Info.plist`、`Resources/Sounds/*.m4a`（14 段）、`Sources/{App,Overlay,Renderer,Common}/` 基础骨架。
- **验收标准**：
  - `./build.sh --no-install` 零警告/零错误构建成功，包内存在 `Contents/Resources/default.metallib` 与 14 个 `.m4a`；
  - 启动后无 Dock 图标、无任何系统权限弹窗，菜单栏正常显示，透明紧致浮窗可随光标移动并跨屏正确更新 `contentsScale`；
  - 此时常驻物理内存（`footprint`）应 **< 10 MB**。
- **风险与应对**：若 `app.js` 内嵌音频结构有微调或 `afconvert` 转换首尾静音偏移，脚本输出时长对比日志，在 `ASSET_SPEC.md` 增补偏移校验。

---

## Phase 2：3D 骨骼引擎与 Metal 2-Pass GPU SDF 渲染器

- **目标**：实现 22° 斜正交 3D 骨骼与高性能 2-Pass GPU SDF，在视觉轮廓、贴纸白边、阴影与毛色上精确对齐 `#sheet`。
- **核心任务**：
  1. 实现 `SpeciesConfig.swift`（完整填装 `black`、`orange` 比例与配色，预留 `dog`/`pug`/`dachshund`/`hamster`/`rabbit` 数据接口）。
  2. 实现 `SkeletonSolver.swift`：3D 躯干/颈部/颅骨/双耳/四肢（双骨 IK + 独立跨步落脚）/12 节软尾，采样输出 ≤ 150 个紧凑椭球结构体。
  3. 编写 `Shaders/CatSDF.metal` 与 `CatRenderer.swift`：3 槽位共享环形 `MTLBuffer` + `256×256 R16Float` Pass 1（Smooth-Min + 小核可分离平滑）+ Pass 2 双缓冲解析渲染（柔和地面投影、暗晕、`outline = 3.1` 纯白贴纸边、毛色与内轮廓边）。
  4. 添加 `--sheet-dump` 离线调试渲染命令，按 8 个离散方向输出静态图对照原网页 `#sheet`。
- **预期产出**：`Sources/Rig/{SpeciesConfig,SkeletonSolver}.swift`、`Shaders/CatSDF.metal`、`Sources/Renderer/CatRenderer.swift`。
- **验收标准**：
  - 无逐帧 `MTLBuffer` 分配（Metal API Validation & Instruments 确认）；
  - 黑猫与橘猫 8 方向静止/迈步截图与 `#sheet` 目视对比高度一致，无锯齿、融合生硬或白边闪烁。
- **风险与应对**：SDF 高斯核尺寸或 `Smooth-Min` 系数 `k` 与原网页有细微胖瘦差异时，开放内部调试参数逐部位对齐后再固化为常量。

---

## Phase 3：16 动作状态机、零权限追踪与全套 Metal 矢量特效

- **目标**：完成全部 16 个动作 Clip、零权限输入追随与摇晃状态机，并将所有附加特效全部迁入 GPU 矢量 Pass。
- **核心任务**：
  1. 按 `ASSET_SPEC.md` 第 3 节实现 `Clips.swift` 全部 16 个动作曲线（含 `lieDown → sleep`、`wake → idle` 衔接与 `hit: 0.4` 命中帧）。
  2. 实现 `InputMonitor.swift`（零权限采集矩阵：坐标、按住状态、事件计数差值、滚轮、打字计数、音量变化、启动通知、层 101 菜单检测）与 `Follower.swift`（拉拽、步态滞回、临界阻尼转向、身体/尾弹簧、轻重摇晃识别、闲置休眠与菜单缩身系数）。
  3. 编写 `Shaders/CatVectorFX.metal` 与 `VectorFXBuilder.swift`：全 GPU 绘制橘猫条纹（受 SDF 裁剪）、3D 颅骨投影眼睛与晕眩螺旋、`MEOW!` 抖动气泡、`stars`（前后分层）、`hearts`、`zzz`、`purr` 呼噜波纹、`impact` 放射线与点击扩散圈。
- **预期产出**：`Sources/Rig/Clips.swift`、`Sources/Physics/{InputMonitor,Follower}.swift`、`Shaders/CatVectorFX.metal`、`Sources/Renderer/VectorFXBuilder.swift`。
- **验收标准**：
  - 全程 16 种动作均可自然触发，无权限弹窗；
  - 菜单弹出缩身动画期间 `CatPanel.frame.size` 保持不变（Shader 内部缩放），无纹理重建卡顿；
  - 轻摇触发 `purr360`，重摇触发 `spinFall`，滚轮触发 `roll`，静止 `1s` 坐下 / `2.2s` 躺下睡觉，打字平滑隐身。
- **风险与应对**：`CGEventSource.counterForEventType` 在极低帧率时偶发合帧，需保证一有位移/滚轮立刻切回高帧率，并在单帧 `leftClicks` > 0 时按队列消费。

---

## Phase 4：光标隐藏与语义回显、独立毛线球与音频系统

- **目标**：落地三大限制中的光标隐藏体验、原网页招牌毛线球玩具与极低能耗音频子系统。
- **核心任务**：
  1. 实现 `PointerOverlay.swift`：动态 `dlsym` 封装私有 CGS API（附 `USE_PRIVATE_CURSOR_API` 编译宏与运行时「隐藏原生箭头」菜单开关）；实现 `96×96 pt` 小窗圆点与真实 `backingScaleFactor` 语义光标回显；注册全局紧急热键 `Ctrl+Opt+Cmd+C`，并在退出/信号终止时保证恢复原生光标。
  2. 实现 `YarnPhysics.swift` 与 `YarnPanel.swift`：15 节拖尾、速度阻尼、重力、多屏 `visibleFrame` 四壁反弹、拍击命中冲量（左/右/双爪），以及基于深度的动态 `order(.above/.below)` 遮挡排序。
  3. 实现 `SoundEngine.swift`：`AVAudioEngine` + 变速节点（黑猫 `1.06` / 橘猫 `0.88` + 随机 `vary`）、3 段循环音（`purr`/`roll`/`sleep`）无缝区间循环与入睡前 `14s` 规则、单外观懒加载与空闲 `1.5s` 自动 `pause()`。
- **预期产出**：`Sources/Overlay/{PointerOverlay,YarnPanel}.swift`、`Sources/Physics/YarnPhysics.swift`、`Sources/Audio/SoundEngine.swift`。
- **验收标准**：
  - 默认箭头成功隐藏，移入文本框/超链接时准确切换为对应锐利语义光标（1x 与 2x 屏均清晰）；关闭开关或按热键 / 退出 App 均 100% 恢复原生箭头；
  - 毛线球可拖拽、抛掷、跨屏反弹、被拍飞且与猫前后遮挡正确，收起后内存回落；
  - 静音/音量调节正常，停止互动 2s 后 `SoundEngine` 进入 paused 状态。
- **风险与应对**：若未来 macOS 版本移除私有符号，`PointerOverlay` 捕获 `ready == false` 并自动静默降级为伴随模式，菜单提示说明且不崩溃；若 `.m4a` 循环接缝有微弱爆音，改用 `.caf`（IMA4/AAC）或调整 `loopStart/loopEnd` 零交叉点。

---

## Phase 5：极限内存/性能 Profiling 与能效打磨

- **目标**：用实测数据验证所有性能、内存与能效目标，补齐锁屏与全屏视频停帧逻辑。
- **核心任务**：
  1. 接入 `com.apple.screenIsLocked` / `screenIsUnlocked` 与显示器休眠通知，触发 **0 Hz 停帧**；新增可选「前台全屏应用时暂停」。
  2. 使用 Xcode Instruments（**VM Tracker / Allocations / Leaks / Metal System Trace / Time Profiler / Energy Impact**）进行 10 分钟以上混合压测（快速移动、连击、重摇、扔毛线球、深睡静置）。
  3. 修复任何内存泄漏、Drawable 重建、Shader 分支热点与主线程阻塞。
- **验收标准（量化门槛）**：
  - 活动监视器 / `vmmap --summary` 实测 Physical Footprint：目标 `≤ 16 MB`；**本机 macOS 27.2.1 实测为 `32–33 MB`**（较压榨前 `49 MB` / 峰值 `55 MB` 下降 **~34%**；其中音频 `caulk` 从 `6.26 MB` 降至 `648 KB`，`IOAccelerator` 从 `9.3 MB` 降至 `4.4 MB`，`IOSurface` 从 `2.9 MB` 降至 `1.6 MB`，剩余为 macOS 27 系统框架底噪与 `Malloc Small` ~13 MB，未达到原理想 `≤ 16 MB`）；
  - 活跃/静置 CPU：启动 3s `3.4%`、静置 16s **`2.2%`**；双缓冲 `maximumDrawableCount = 2` 下 2s `sample` **0 次 `nextDrawable()` 阻塞**；
  - 睡眠降频至 `8 Hz`；锁屏与开启「全屏应用时自动暂停」进入全屏时彻底销毁 `CADisplayLink`（**0 Hz**）。
- **风险与应对**：若 `AVAudioEngine` 或 Metal `CV/CADisplayLink` 出现驻留底噪超预算，重点检查音频缓冲区大小、Drawable 数与 `autoreleasepool` 作用域。

---

## Phase 6：自动化测试、签名公证与分发打包

- **目标**：建立回归测试体系并输出可独立分发的 Universal Binary 安装包。
- **核心任务**：
  1. 编写 `Tests/LogicTests.swift`，接入 `--logictest` CLI 入口（覆盖步态滞回、摇晃折返判定、闲置状态跳转、毛线球反弹、音频循环边界与预留物种配置校验）。
  2. 完成多屏与 DPI 人工回归清单（单屏 120Hz、双屏 120Hz+60Hz 混搭、2x+1x 混搭、全屏视频/游戏、菜单弹出缩身、强制 `kill -9` 后光标恢复策略检查）。
  3. 完善 `build.sh` 支持 Universal Binary（`arm64` + `x86_64`）与可选 Developer ID 签名、`notarytool` 公证及 DMG 打包脚本。
- **验收标准**：
  - `"build/Cat Cursor.app/Contents/MacOS/CatCursor" --logictest`（兼 `--selftest`）：**20 / 20 全部 PASS**（退出码 `0`），含全 16 动作橘猫峰值顶点数（实测 `6564 <= 10240`）与 22.05kHz 单声道循环切换/停机冷重载校验；
  - 产出 `arm64 + x86_64` Universal Binary（可执行文件 `1.3 MB`，完整 `.app` **`1.6 MB`**，`default.metallib` `51 KB`），通过 `lipo -info` 与 `codesign --verify --deep --strict` 校验；`build.sh` 已内置 `--dmg`、`SIGN_IDENTITY`、`NOTARY_PROFILE` 可选发布流程。
