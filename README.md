# Cat Cursor

**Cat Cursor** 是一款基于 **Swift 5 + 纯 AppKit + Metal GPU SDF + AVAudioEngine** 构建的 macOS 原生桌面伴随应用。它在你的鼠标指针旁饲养一只实时 3D 骨骼解算、带纯白贴纸描边与柔和地面投影的桌面猫咪，能够随你的点击、移动、摇晃、滚轮、拖拽、打字与系统音量变化做出自然生动的反馈，同时保持极低的 CPU、GPU 与内存占用。

- **平台支持**：macOS 14.0+（Apple Silicon `arm64` / Intel `x86_64` Universal Binary）
- **版本**：`0.1.6`
- **零重型框架**：纯 AppKit 菜单栏常驻应用（`LSUIElement = true`），不引入 SwiftUI、Combine、CoreData、WebKit 或 Electron
- **零权限与纯离线**：无需辅助功能或输入监控权限，完全本地运行，零网络请求

---

## 目录

- [核心功能](#核心功能)
- [16 种动作与触发条件](#16-种动作与触发条件)
- [14 段动态音效与触发说明](#14-段动态音效与触发说明)
- [菜单栏与设置面板](#菜单栏与设置面板)
- [多显示器、原生光标与隐私设计](#多显示器原生光标与隐私设计)
- [性能与资源占用](#性能与资源占用)
- [构建、安装与诊断](#构建安装与诊断)
- [项目目录结构](#项目目录结构)
- [技术架构要点](#技术架构要点)
- [常见问题](#常见问题)

---

## 核心功能

- **实时 3D 骨骼与贴纸描边渲染**：逐帧解算躯干、脖颈、四肢双骨逆向运动学（IK）、12 节柔性尾巴与颅骨投影五官；通过 Metal Compute 生成平滑有符号距离场（SDF），绘制无限抗锯齿的纯白贴纸外描边、毛色填充、内轮廓分界线及柔和地面投影。
- **双猫外观自由切换**：
  - **黑猫**：金黄圆瞳、深灰内轮廓，音效音调 `1.06x`；
  - **橘猫**：橘色虎斑（含躯干、四肢、尾巴、尾尖斑与头面条纹实时曲面投影裁剪），音效音调 `0.88x`。
- **50% ~ 150% 无损等比缩放**：默认 `116%`，支持滑块拖动及悬停鼠标滚轮 / 触控板微调，全程矢量与 GPU SDF 渲染，任意比例边缘锐利无锯齿。
- **桌面毛线球互动**：随时从菜单栏扔出金黄毛线球，支持左键抓取抛掷、多屏边界碰撞反弹、15 节拖尾毛线物理模拟与右键收起；猫咪挥爪时会真实击飞毛线球，并按地面深度自动切换前后遮挡层级。
- **高响应动作手感**：
  - 点击拍爪作为独立叠加层立即起跳（边走边拍不打断步态，支持连点接力）；
  - 剧烈往复摇晃原地演出晕倒摔翻，起身远距追回采用「前 95% 二次爆发加速越来越快 + 最后 50pt 柔和收脚轻停」曲线，且步频随速度动态提速防滑步；
  - 轻柔往复晃动触发开心打呼噜转圈与飘爱心，鼠标远离后自动打断追回。

---

## 16 种动作与触发条件

| 动作 | 英文标识 | 触发条件与表现 |
| :--- | :--- | :--- |
| 站立呼吸 | `idle` | 鼠标停下片刻未进入端坐时，站立呼吸、轻摆尾巴并偶尔眨眼 |
| 散步 | `walk` | 缓慢或常规速度移动鼠标时，四足交替跟步行走 |
| 奔跑 | `run` | 快速甩动鼠标或眩晕起身后远距追回时，四腿疾驰奔跑 |
| 端坐 | `sit` | 鼠标静止超过 `1.0s` 时，自动端坐下来休息 |
| 加载中 | `loading` | 启动其他应用且系统处于加载忙碌状态时，额头浮现旋转加载圈 |
| 趴下 | `lieDown` | 端坐静止超过 `2.2s` 时，自动蜷缩趴下准备入睡 |
| 打盹睡觉 | `sleep` | 趴下后进入闭眼沉睡，飘起 `Z z` 并在前 14 秒轻柔打呼噜 |
| 唤醒起身 | `wake` | 趴下或沉睡时，移动鼠标超过 `5pt` 或点击即可唤醒起身 |
| 拍左爪 | `pawLeft` | 点击鼠标左键（或触控板轻点）时，挥动左爪快速拍击并泛起扩散环 |
| 拍右爪 | `pawRight` | 点击鼠标右键时，挥动右爪快速拍击 |
| 双爪齐拍 | `pawBoth` | 点击鼠标中键时，双前爪同时高抬齐拍 |
| 晕倒摔翻 | `spinFall` | 剧烈往复摇晃鼠标时，原地转圈仰摔、蚊香眼并头顶冒金星 |
| 打呼噜转圈 | `purr360` | 轻柔往复晃动鼠标时，开心转圈、呼噜波纹与爱心特效 |
| 伸懒腰 | `stretch` | 长按鼠标左键并拖拽时触发伸懒腰拉伸姿态 |
| 喵叫 | `meow` | 调节系统音量变化时，抬头张嘴露出舌头与尖牙并冒出 `MEOW!` 气泡 |
| 翻滚 | `roll` | 滑动鼠标滚轮或触控板双指滚动时，团成一球随滚动方向翻滚 |

---

## 14 段动态音效与触发说明

全部音频采用 `22.05kHz` 单声道 PCM 懒加载解码，自动随黑猫（`1.06x`）与橘猫（`0.88x`）调整音调，互斥循环音共享单路变调通道：

| 音效分组 | 对应音频文件 | 播放模式 | 触发场景 |
| :--- | :--- | :--- | :--- |
| 大声喵叫 | `meow1.m4a` ~ `meow4.m4a` | 随机单次 | 调高系统音量时随机播放 |
| 轻声咪叫 | `mew1.m4a` ~ `mew2.m4a` | 随机单次 | 调低系统音量或开启音效时随机播放 |
| 拍爪声 | `pat.m4a` / `pats.m4a` | 单次（常驻微缓冲） | 左/右键单爪拍击播放 `pat`，中键双爪齐拍播放 `pats` |
| 开心打呼噜 | `purr.m4a` | 无缝循环 | 轻柔晃动触发转圈撒娇时循环播放 |
| 翻滚滚动声 | `roll.m4a` | 无缝循环 | 滚动滚轮或触控板翻滚时循环播放 |
| 打盹呼噜 | `sleep.m4a` | 无缝循环 | 静止入睡后的前 14 秒轻柔播放 |
| 拖拽 / 落地 / 晕倒 | `rub.m4a` / `drop.m4a` / `fall.m4a` | 单次 | 长按左键拖拽 (`rub`)、松开 (`drop`)、剧烈摇晃晕倒 (`fall`) |

---

## 菜单栏与设置面板

应用在系统右上角菜单栏驻留一只实时渲染的小猫图标：

- **左击图标**：快速暂停 / 启用猫咪（暂停时图标半透明并立即恢复原生鼠标箭头）。
- **右击图标**：弹出精简 4 项菜单：**暂停猫咪 / 启用猫咪**、**扔出毛线球 / 收起毛线球**、**设置…**（`⌘,`）、**退出 Cat Cursor**（`⌘Q`）。
- **全局快捷键**：`⌃⌥⌘C`（`Ctrl + Option + Command + C`）随时快速暂停或启用猫咪。

纯 AppKit 卡片式设置面板支持 **跟随系统 / 浅色 / 暗黑** 三态主题切换（实时动态重绘，零闪烁），包含 4 个标签页：

1. **通用**：启用猫咪、开机自启动（基于 `SMAppService`，需移入 `/Applications` 目录）、全局快捷键提示、**主题**（跟随系统 / 浅色模式 / 暗黑模式三态胶囊开关）、隐藏原生鼠标箭头、打字时自动隐藏、全屏应用时自动暂停（`0 Hz`）。
2. **外观**：
   - 独立 Metal 实时展示舞台（每 **30 秒**随机不重复轮播全部 16 个动作，点击画布可立即切换下一个，下方实时显示当前动作的触发条件说明）；
   - **4×4 全动作切换矩阵**，点击任意按钮立即演示该动作 30 秒；
   - 黑猫 / 橘猫外观选择卡片；
   - `50% ~ 150%` 缩放滑块（支持拖动、悬停滚轮微调与一键重置 `116%`）；
   - 切换离开「外观」页、最小化或窗口被其他应用完全遮挡时，预览画布自动 **0 Hz 停帧**并释放显存。
3. **音效**：音效开关、音量滑块（支持滚轮微调 `0% ~ 100%`），以及全部 7 组 14 段音效的场景说明与实时试听按钮（随当前猫外观音调播放）。
4. **关于**：动态渲染应用徽标、版本号、架构与隐私声明。

---

## 多显示器、原生光标与隐私设计

- **多显示器与异构 DPI 无缝切换**：
  - 按需懒创建当前活跃屏的紧致 `CatPanel` 槽位（不预热副屏），非活跃副屏闲置 `10s` 或进入暂停/全屏/锁屏后彻底销毁释放 IOSurface；
  - 针对异构 DPI 共享接缝自动钳制窗口边界，并由着色器 `viewScale` 精确反向补偿偏移，猫脚底世界坐标零脱离；
  - 切换显示器后 `60ms` 异步防抖重绑 `CADisplayLink`，适配不同屏幕的刷新率（最高 `120Hz` ProMotion）与缩放比例。
- **原生光标智能隐藏与语义回显**：
  - 启用隐藏原生箭头时，通过单屏零内容透明宿主窗与紧致圆点/语义光标子层定位（与猫咪同一 `CATransaction` 原子呈递，日常移动 0 次 `setFrameOrigin` IPC）；遇到文本输入（I-beam）、手型链接、窗口缩放等语义光标时，按所在屏幕真实 `backingScaleFactor` 自动抓取回显；
  - 检测到远程桌面软件接管鼠标或浮窗被系统界面遮挡时自动安全交还原生光标，物理鼠标恢复操作后自动无缝接回；
  - 自动过滤 macOS「摇动鼠标指针以定位」放大箭头并节流，避免大位图拷贝；遇第三方应用抢占光标时自动退避避免闪烁；
  - 退出或捕获 `SIGTERM` / `SIGINT` 信号时必恢复系统原生鼠标箭头。
- **零权限与隐私保护**：
  - 不使用 `CGEventTap`，不请求辅助功能（Accessibility）或输入监控（Input Monitoring）权限；
  - 「打字时自动隐藏」仅读取系统键盘按下事件计数，绝不读取、记录或上传任何按键内容；
  - 菜单栏或右键菜单弹出期间通过事件驱动短脉冲（`15/55/130ms`）即时检测到菜单窗口并快速缩身（`0.58x`）避免遮挡选项文字，可在「设置 → 通用 → 桌面交互」中随时开关「弹出菜单时自动缩小」。

---

## 性能与资源占用

以下数据采集自 macOS `27.2.1`（`arm64`，双屏：内建 Retina 120Hz + 外接 2560×1440 75Hz）：

| 指标 | 实测值 | 机制说明 |
| :--- | :--- | :--- |
| 应用二进制体积 | **`2.4 MB`**（Universal `arm64 + x86_64`） | 离线预编译 `default.metallib` 仅 `62 KB`；纯 Swift + AppKit，零重型框架 |
| 常驻物理内存（Footprint） | 运行态稳态 **`30.8~32 MB`**（`IOAccelerator 3.7 MB`、`IOSurface 800 KB`）；暂停态 **`16.5 MB`** | 暂停态零触碰 Metal 栈，`IOSurface` 归零；双态 `leaks` 均为 **`0 bytes`** |
| 桌面静置 / 深睡 CPU | 深睡 `5Hz` 稳态 **`0.4%`**（`POWER 0.4`）；暂停态 **`0.0%`** | 静止超 `2.5s` 后台 `pollTimer` 自动 `0Hz` 挂起，`PointerOverlay` 与 `InputMonitor` 均零空转，活跃期关闭全局 `.mouseMoved` 监听 |
| GPU Compute 管线 | **`3 Pass`** | `160×160` 预处理支撑表 + 距离场 + `16×16` 线程组融合平滑卷积（紧致 AABB Quad） |
| 睡眠 / 锁屏 / 全屏能耗 | **`5 Hz / 0 Hz`** | 深度睡眠降至 `5Hz`（带 `0.3s` 降档滞回）；锁屏与全屏应用彻底停帧并摘除监听；`allowsNextDrawableTimeout = true` 防主线程无限等待 |
| 音频内存与后台唤醒 | 空闲 **`0 Hz` 零唤醒 + `25s` teardown** | `22.05kHz` 单声道直连 `mainMixerNode` 懒加载；按需 `fadeTimer` 淡变完即挂起，`DispatchWorkItem` 三段式 `1.5s` `pause()` / `10s` `stop()` / `25s` 彻底释放引擎 |
| 自动化回归测试 | **`88 / 88 PASS`** | 覆盖 16 动作、14 音频、并发锁/共享与私有资源压测、1x 像素哈希光标签名、多语言全屏白名单、后台 0Hz 挂起、毛线球 60Hz 节流与拍飞首帧重绘、多屏拓扑、零内容固定宿主同帧事务提交、低频微移光标轻量同步、菜单零延迟缩身开关、远控光标放行与全事件接管/按需探针门控、系统遮挡防双光标与短路回退、音量增减差异化与 `HasProperty` 多通道监听零泄漏、统一光标门控、设置窗登录项回焦观察者清零、滑块去重、多类型偏好与预览首帧零甩头 |

> 注：打开设置面板后，macOS 27 系统 AppKit 控件框架会动态加载界面渲染组件缓存；关闭设置面板会立即停帧并释放预览显存与顶点缓冲。

---

## 构建、安装与诊断

### 环境要求

- macOS `14.0+`
- Xcode Command Line Tools（`swiftc`、`codesign`、`lipo`）
- `MetalToolchain`（可选；安装后离线预编译 `default.metallib`，未安装时自动打包 `.metal` 源码回退）

### 常用构建命令

```zsh
# 构建当前架构并打包至 build/Cat Cursor.app（不安装）
./build.sh --no-install

# 构建 Universal Binary（arm64 + x86_64）
./build.sh --universal --no-install

# 构建并安装到 ~/Applications/Cat Cursor.app
./build.sh --universal --install

# 可选：Developer ID 签名、公证并生成 DMG
SIGN_IDENTITY="Developer ID Application: ..." NOTARY_PROFILE="my-profile" ./build.sh --universal --dmg --no-install
```

### 自动化测试与离线导出

```zsh
# 运行全部 88 项核心逻辑、并发安全、能耗与物理回归测试
"build/Cat Cursor.app/Contents/MacOS/CatCursor" --logictest

# 导出 8 方向双猫轮廓与条纹视觉验收图（1920×480）
"build/Cat Cursor.app/Contents/MacOS/CatCursor" --sheet-dump /tmp/cat_sheet.png

# 导出 4×4 全 16 动作与特效视觉验收图（960×960）
"build/Cat Cursor.app/Contents/MacOS/CatCursor" --actions-dump /tmp/cat_actions.png
```

---

## 项目目录结构

```text
cat-cursor/
├── build.sh                                # 构建脚本（离线 metallib、Universal、签名公证、DMG）
├── Resources/
│   ├── AppIcon.icns                        # 全套 10 尺寸 macOS 应用图标
│   ├── Info.plist                          # Bundle 元信息（LSUIElement=true, min macOS 14.0）
│   └── Sounds/                             # 14 段 .m4a 音效与循环区间 manifest.json
├── Scripts/
│   ├── create_pretty_dmg.sh                # 风格 B 暖调精装 DMG 打包与 Finder 布局脚本
│   └── generate_dmg_bg.swift               # 1320×800 @ 144 DPI Retina 安装背景生成器
├── Shaders/
│   ├── CatSharedTypes.h                    # Swift/Metal 共享结构体唯一定义
│   ├── CatSDF.metal                        # 3-Compute-Pass SDF 融合卷积与合成
│   └── CatVectorFX.metal                   # 条纹裁剪、五官与前景/后景矢量特效着色器
├── Sources/
│   ├── App/
│   │   ├── main.swift                      # 极简启动与 CLI 诊断入口
│   │   ├── AppDelegate.swift               # 菜单栏图标、4 项右击菜单、全局快捷键与防双开
│   │   ├── CatAvatarRenderer.swift         # 无状态离屏头像渲染辅助
│   │   ├── Preferences.swift               # OSAllocatedUnfairLock 偏好存储与防抖落盘接口
│   │   ├── DiagnosticsRunner.swift         # 离线导图、静态头像预渲染与 88 项自动化回归测试
│   │   └── Settings/
│   │       ├── SettingsWindowController.swift      # 4 Tab 卡片式设置面板、按 Tab 懒加载与试听令牌
│   │       ├── SettingsWindowController+Tabs.swift # 各标签页视图构造扩展
│   │       ├── CatPreviewView.swift                # 独立 1 槽 Metal 预览画布与 30s 动作轮播器
│   │       └── SettingsUIKit.swift                 # 动态深浅色主题色表、滚轮滑块与卡片控件工厂
│   ├── Audio/
│   │   └── SoundEngine.swift               # 22.05kHz 单声道懒加载引擎与三段式休眠/teardown
│   ├── Common/
│   │   ├── MathTypes.swift                 # 向量/投影数学工具与 Swift/Metal 对齐结构体
│   │   └── SharedTypes.swift               # CoatId、层级常量、音频快照、特效结构、单位圆 LUT 与弱代理
│   ├── Overlay/
│   │   ├── OverlayPanelBase.swift          # 无边框穿透透明浮窗基类
│   │   ├── CatPanel.swift                  # 零内容固定屏宿主窗与紧致三缓冲 Metal 子层
│   │   ├── YarnPanel.swift                 # 按需创建的毛线球浮窗、60Hz 节流与深度排序
│   │   ├── ScreenPanelManager.swift        # 多屏元数据缓存与按需懒建/10s 闲置销毁
│   │   ├── PointerOverlay.swift            # 单屏零内容宿主窗、光标退避与同帧语义光标回显
│   │   └── OverlayCoordinator.swift        # 多屏调度、同帧原子事务呈递、0.3s 滞回与 5Hz 深睡
│   ├── Physics/
│   │   ├── Follower.swift                  # 16 动作状态机、摇晃识别、拍爪叠加层与渐进加速追回
│   │   ├── ShakeDetector.swift             # 轻/重往复摇晃折返识别器
│   │   ├── InputMonitor.swift              # 零权限按需输入监听、静止 0Hz 挂起与全屏暂停摘除
│   │   ├── RemoteInputDetector.swift       # 零权限远程桌面输入识别与物理鼠标接管恢复
│   │   ├── SystemVolumeWatcher.swift       # CoreAudio 多通道 C 函数指针监听器（异步启停零泄漏）
│   │   ├── WindowStateProbe.swift          # 零桥接 WindowServer 探针（多语言白名单与刘海屏兼容）
│   │   └── YarnPhysics.swift               # 毛线球重力、弹性碰撞与 15 节拖尾物理
│   ├── Renderer/
│   │   ├── MetalContext.swift              # Metal 设备与 Compute/Render 管线加载
│   │   └── CatRenderer.swift               # 2 槽在飞配三缓冲渲染器、同帧事务呈递、.empty 退页与静态导出
│   └── Rig/
│       ├── SpeciesConfig.swift             # 黑猫 / 橘猫配色与骨骼维度配置
│       ├── Pose.swift                      # 骨骼姿态数据结构与插值
│       ├── Clips.swift                     # 16 个动作关键帧（扁平连续存储）与精确 legCycle
│       ├── SkeletonSolver.swift            # 3D 骨骼 IK、尾巴递推、椭球投影与特征值阴影
│       ├── SkeletonSolver+Stripes.swift    # 橘猫虎斑条纹丝带
│       ├── SkeletonSolver+Face.swift       # 颅骨投影五官、加载圈与矢量三角化
│       └── VectorFXBuilder.swift           # 星星、Z z、爱心、呼噜波纹、拍击线与 MEOW! 气泡构建
└── docs/
    ├── ARCHITECTURE.md                     # 架构设计文档
    ├── ASSET_SPEC.md                       # 视觉与音频规格文档
    └── IMPLEMENTATION_PLAN.md              # 分阶段实施文档
```

---

## 技术架构要点

1. **3-Compute-Pass Metal SDF + 矢量混合管线**：
   - CPU 解算每帧 ≤ 150 个 3D 椭球与 ≤ 200 条线段包围盒，写入共享环形 `MTLBuffer`；
   - GPU Compute 依次执行 `sdf_precompute_supports` → `sdf_build_parts` → `sdf_postprocess_fused`（`16×16` 线程组融合卷积与虚拟边界映射），最终距离场写入 `texOut`（`rg16Float`）与 `texRim`（`r8Unorm`）；
   - Render Pass 在同一命令缓冲区内按顺序合成：地面投影与外晕 → 后景特效 → 白边贴纸与毛色本体 → 裁剪后的橘猫条纹 → 眼睛/口腔/加载圈 → 内轮廓分界描边 → 前景特效。
2. **线程安全与渲染实例隔离**：
   - 全仓并发状态统一由 `OSAllocatedUnfairLock` 保护，后台音频队列仅消费不可变 `AudioSettingsSnapshot`；
   - 桌面 `CatRenderer.shared`（2 槽在飞配三缓冲 `CAMetalLayer`，防止 scanout 占槽阻塞主线程 `nextDrawable()`）与设置预览画布（独立 1 槽实例）彻底隔离；
   - 离屏 `CatRenderer.renderToCGImage` 为纯静态无状态方法，使用局部临时纹理与缓冲并在完成后标 `.empty`，绝不提前激活 `CatRenderer.shared`。
3. **全方位防卡顿与低能耗保护**：
   - 所有 `CAMetalLayer` 开启 `allowsNextDrawableTimeout = true`（超时返回 `nil`，GPU 满载时优雅跳帧而不阻塞主线程）；
   - 后台 `CGWindowListCopyWindowInfo` 采用 `Int32` + `.sInt32Type` 准确解析窗口层级，并在闲置期降频或跳过无谓查询；
   - `InputMonitor` 拆分按需 `.mouseMoved` 监听并在全屏暂停态摘除全部监听；锁屏/息屏/全屏彻底销毁 `CatPanel` 释放 IOSurface；
  - 菜单栏与关于页头像在构建期离线预渲染为 4 张静态 PNG 打包至 `Resources/Avatars/`，暂停态（`enabled=0`）全程零触碰 Metal 框架。

---

## 常见问题

**Q：设置面板里的「开机自启动」打开后提示失败怎么办？**
请将 `Cat Cursor.app` 移动到 `/Applications` 目录后再开启该开关；macOS 的 `SMAppService` 仅支持从标准应用目录注册登录项。

**Q：不想隐藏系统默认鼠标箭头，可以只留一只小猫伴随吗？**
可以。在菜单栏右击小猫 → **设置…** → **通用**，关闭 **隐藏原生鼠标箭头** 即可切回原生光标伴随模式；也可以随时按 `⌃⌥⌘C` 暂停/启用。

**Q：玩全屏游戏或看全屏视频时想让猫咪完全不占性能怎么办？**
在 **设置…** → **通用** 中开启 **全屏应用时自动暂停**，检测到全屏普通窗口后应用会自动停帧至 `0 Hz` 并恢复原生光标，退出全屏后自动恢复。

**Q：在没有安装 `MetalToolchain` 的 Mac 上能否正常构建？**
可以。`build.sh` 会自动检测环境；未检测到 `xcrun metal` 时会打包 `Shaders/*.metal` 源码并在首次启动时通过运行时编译回退加载。
