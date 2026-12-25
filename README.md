# Cat Cursor (macOS Native)

基于 **Swift + 纯 AppKit + Metal 2-Pass GPU SDF** 实现的极致高性能、极低内存 macOS 原生桌面伴随应用，100% 复刻 [cat-cursor-xi.vercel.app/#sheet](https://cat-cursor-xi.vercel.app/#sheet) 的 3D 骨骼动作、贴纸轮廓视觉、交互物理与音效资源，并结合开源项目 [brocketdesign/cat-cursor](https://github.com/brocketdesign/cat-cursor) 的 macOS 平台突破经验补齐其多屏与性能短板。

> **当前状态**：`Phase 0`（Git 仓库初始化与架构/资源/实施规划文档）已完成，等待审阅确认后进入 `Phase 1` 编码。

---

## 核心性能与内存目标

| 指标 | 目标预算 | 说明 |
| :--- | :--- | :--- |
| 常驻内存（Physical Footprint） | **~8–16 MB**（目标 10–15 MB） | 紧致双缓冲浮窗 + 预编译 `.metallib` + 零 SwiftUI / WebKit / Electron |
| 活跃 CPU / GPU 占用（120Hz） | **CPU < 0.5% / GPU < 1%** | CPU 仅解算骨骼与物理（< 0.05 ms/帧），SDF 与矢量特效全 GPU 执行 |
| 睡眠 / 锁屏功耗 | **8 Hz / 0 Hz** | 睡眠自动降频至 8 Hz；锁屏与全屏独占视频/游戏彻底停帧 |
| 系统权限申请 | **零权限弹窗** | 不使用 `CGEventTap`，采用免权限公开事件计数与滚轮监听 |
| 音频资源与功耗 | **按需懒加载 + 空闲休眠** | 转码精简 `.m4a`，仅解码当前猫外观，空闲 1.5s 自动暂停 `AVAudioEngine` |

---

## 技术栈与核心亮点

- **零重型框架依赖**：纯 AppKit 菜单栏常驻应用（`LSUIElement = true`），不引入 SwiftUI、Combine、CoreData、WebKit。
- **Metal 2-Pass GPU SDF 渲染**：CPU 输出 ≤ 150 个 3D 椭球至共享环形 `MTLBuffer`，GPU Pass 1 写入 `256×256 R16Float` 单通道距离场（仅 128 KB）并做平滑融合，Pass 2 双线性采样直接画出无限抗锯齿的纯白贴纸描边（`outline = 3.1`）、本体填色、内轮廓边与柔和地面半影，同帧叠加矢量 Pass 绘制条纹、眼睛、星星、`Z z`、爱心、呼噜波纹与抖动 `MEOW!` 气泡。
- **紧致多浮窗架构**：严禁全屏透明大窗。猫主窗固定紧致尺寸（菜单弹出缩小时改为 Shader 内缩放，避免逐帧重建 Metal Drawable）、独立 `96×96 pt` 光标点/语义回显窗、按需创建的独立毛线球浮窗与动态前后遮挡排序。
- **macOS 三大限制系统级解法**：
  1. **全局隐藏原生箭头 + 语义光标回显**：动态 `dlsym` 调用私有 CGS API 隐藏默认箭头，遇 I-beam / 手型 / 缩放光标自动按真实 `backingScaleFactor` 抓取回显；提供菜单栏开关一键切回纯公开 API 伴随模式，配紧急快捷键 `Ctrl+Opt+Cmd+C`。
  2. **零权限全局输入**：放弃 `CGEventTap`，组合 `NSEvent.mouseLocation`、`NSEvent.pressedMouseButtons`、`CGEventSource.counterForEventType`、`.scrollWheel` 全局监听与 Carbon `RegisterEventHotKey`。
  3. **多显示器 / 混搭刷新率 / 动态 DPI**：监听 `didChangeBackingPropertiesNotification` 同步 `contentsScale` 与 `drawableSize`，监听 `didChangeScreenNotification` 在 60Hz / 120Hz 屏幕间重建 `CADisplayLink`。
- **资源唯一基准**：全部视觉配色、3D 骨骼比例、16 个动作 Clip、物理阈值与内嵌音频 100% 取自 `https://cat-cursor-xi.vercel.app/#sheet`（及其 `/app.js`）。首期启用 **黑猫 (`black`) + 橘猫 (`orange`)**、全部 **16 个动作**、**毛线球**与 **14 段核心音频**，架构预留其余 **5 种动物**（`dog`、`pug`、`dachshund`、`hamster`、`rabbit`）与 **29 段音频**扩展位。

---

## 开发环境要求

- **目标系统**：macOS 14.0+（Apple Silicon `arm64` / Intel `x86_64` Universal Binary）
- **开发工具**：Xcode Command Line Tools、`MetalToolchain`（可选；安装后离线预编译 `default.metallib`，未安装时自动回退至 `MTLBinaryArchive` 缓存方案）、`afconvert`、`git`

本机已验证环境：

- macOS `27.2.1`（`arm64`，Build `26B131`）
- Swift `6.4.4`（`swiftlang-6.4.4.3.6`）
- Xcode `27.3`（Build `27C47`）
- `MetalToolchain`：`installed`（`Apple metal version 32023.928`，`metallib` 可用）
- `afconvert` / `git`：就绪

---

## 规划文档导航

| 文档 | 内容摘要 |
| :--- | :--- |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | 内存量化预算、代码目录蓝图、Metal 2-Pass GPU SDF 管线、紧致多浮窗设计、macOS 三大限制落地方案、音频子系统与隐私合规 |
| [docs/ASSET_SPEC.md](docs/ASSET_SPEC.md) | 唯一来源提取管线、黑猫/橘猫及 5 种预留动物色值与骨骼比例、全局视觉常量、16 个动作 Clip、物理与毛线球阈值、43 段音频清单与循环参数 |
| [docs/IMPLEMENTATION_PLAN.md](docs/IMPLEMENTATION_PLAN.md) | Phase 0 ~ Phase 6 分阶段实施任务、产物清单、量化验收标准与风险应对 |

---

## 致谢与参考

- 视觉设计、动作状态、物理参数与音频资源来源：[cat-cursor-xi.vercel.app/#sheet](https://cat-cursor-xi.vercel.app/#sheet)（概念源自 `@bitan_builds`）。
- macOS 零权限输入、私有 CGS 光标隐藏与紧致浮窗架构参考：[brocketdesign/cat-cursor](https://github.com/brocketdesign/cat-cursor)。
