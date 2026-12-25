# Cat Cursor (macOS Native)

基于 **Swift + 纯 AppKit + Metal 2-Pass GPU SDF** 实现的极致高性能、极低内存 macOS 原生桌面伴随应用，100% 复刻 [cat-cursor-xi.vercel.app/#sheet](https://cat-cursor-xi.vercel.app/#sheet) 的 3D 骨骼动作、贴纸轮廓视觉、交互物理与音效资源，并结合开源项目 [brocketdesign/cat-cursor](https://github.com/brocketdesign/cat-cursor) 的 macOS 平台突破经验补齐其多屏与性能短板。

> **当前状态**：`Phase 0 ~ Phase 6` 全部完成。已产出 `arm64 + x86_64` Universal Binary（`1.3 MB`，完整 `.app` 包 `1.6 MB`），`--logictest` **20 / 20 PASS**。

---

## 核心性能与内存（目标预算 vs 实测基线）

| 指标 | 初始预算目标 | macOS 27.2.1 实测结果（`Cat Cursor.app`） | 说明 |
| :--- | :--- | :--- | :--- |
| 常驻内存（Physical Footprint） | `≤ 16 MB` | **32–33 MB**（优化前 `49 MB` / 峰值 `55 MB`） | 音频 `caulk` 降至 `648 KB`（-90%），`IOAccelerator` 降至 `4.4 MB`（-53%），`IOSurface` 降至 `1.6 MB`（-46%）；剩余主要为 macOS 27 AppKit/Metal/CoreAudio 进程底噪与 MallocSmall（~13 MB） |
| 活跃 CPU（120Hz / 闲置） | `CPU < 0.5%` | 启动 3s `3.4%` → 静置 16s **`2.2%`** | `maximumDrawableCount = 2` 实测 `sample` 零 `nextDrawable()` 阻塞 |
| 睡眠 / 锁屏 / 全屏停帧 | `8 Hz / 0 Hz` | **8 Hz / 0 Hz** | 锁屏与显示器休眠彻底停帧；菜单栏提供「全屏应用时自动暂停」开关 |
| 系统权限申请 | 零权限弹窗 | **零权限弹窗** | 不使用 `CGEventTap`；全局 `NSEvent` 点击监听独占零延迟通道 |
| 包体与音频资源 | 极简轻量 | **`.app` 总计 `1.6 MB`** | Universal 二进制 `1.3 MB`、`default.metallib` `51 KB`、14 段 `.m4a` `236 KB`；22.05kHz 单声道懒加载，空闲 1.5s `pause()` / 10s `stop()` 回收大缓冲 |

## 构建、测试与运行

```zsh
# 构建 Universal 二进制（arm64 + x86_64）并打包 .app（不安装到 ~/Applications）
./build.sh --universal --no-install

# 运行 20 项全链路逻辑与资源回归测试
"build/Cat Cursor.app/Contents/MacOS/CatCursor" --logictest

# 可选：Developer ID 签名、公证并生成 DMG
SIGN_IDENTITY="Developer ID Application: ..." NOTARY_PROFILE="my-profile" ./build.sh --universal --dmg --no-install
```

---

## 技术栈与核心亮点

- **零重型框架依赖**：纯 AppKit 菜单栏常驻应用（`LSUIElement = true`），不引入 SwiftUI、Combine、CoreData、WebKit。
- **Metal 2-Pass GPU SDF 渲染**：CPU 输出 ≤ 150 个 3D 椭球至共享环形 `MTLBuffer`，GPU Pass 1 写入 `256×256 R16Float` 单通道距离场（仅 128 KB）并做平滑融合，Pass 2 双线性采样直接画出无限抗锯齿的纯白贴纸描边（`outline = 3.1`）、本体填色、内轮廓边与柔和地面半影，同帧叠加矢量 Pass 绘制条纹、眼睛、星星、`Z z`、爱心、呼噜波纹与抖动 `MEOW!` 气泡。
- **紧致多浮窗架构**：严禁全屏透明大窗。猫主窗固定紧致尺寸（`260×260 pt` 双缓冲，菜单弹出缩小时改为 Shader 内缩放，避免逐帧重建 Metal Drawable）、独立 `96×96 pt` 光标点/语义回显窗、按需创建的独立毛线球浮窗与动态前后遮挡排序。
- **macOS 三大限制系统级解法**：
  1. **全局隐藏原生箭头 + 语义光标回显**：动态 `dlsym` 调用私有 CGS API 隐藏默认箭头，遇 I-beam / 手型 / 缩放光标自动按真实 `backingScaleFactor` 抓取回显；提供菜单栏开关一键切回纯公开 API 伴随模式，配紧急快捷键 `Ctrl+Opt+Cmd+C`。
  2. **零权限全局输入**：放弃 `CGEventTap`，组合 `NSEvent.mouseLocation`、`NSEvent.pressedMouseButtons`、免权限全局/本地 `NSEvent` 点击监听（按 `ev.eventNumber` 去重）、`.scrollWheel` 全局监听、键盘计数淡出与 Carbon `RegisterEventHotKey`。
  3. **多显示器 / 混搭刷新率 / 动态 DPI**：单屏归属干净迁移（`orderOut` → 切 `backingScaleFactor` → `jumpToScreenBoundary` → 重建 `CADisplayLink`），仅钳制异构 DPI 共享接缝边并用 Shader `viewScale.zw` 精确补偿偏移（偏差 `2.38e-6 pt`）。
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
