# Cat Cursor

**Cat Cursor** 是一款基于 **Swift 5 + 纯 AppKit + Metal GPU SDF + AVAudioEngine** 构建的 macOS 原生桌面伴随应用。它在你的鼠标指针旁饲养一只实时 3D 骨骼解算、带纯白贴纸描边与柔和地面投影的桌面萌宠（内置黑猫、橘猫、棕狗、巴哥犬、腊肠犬、金毛、仓鼠与灰兔 8 款外观），能够随你的点击、移动、摇晃、滚轮、拖拽、打字与系统音量变化做出自然生动的反馈，同时保持极低的 CPU、GPU 与内存占用。

- **系统要求**：**macOS 14.0 (Sonoma) 及以上**（支持 Apple Silicon `arm64` 与 Intel `x86_64` Universal Binary，需支持 Metal；暂不支持 macOS 13 Ventura 及更早版本）
- **版本**：`0.3.1`
- **零重型框架**：纯 AppKit 菜单栏常驻应用（`LSUIElement = true`），不引入 SwiftUI、Combine、CoreData、WebKit 或 Electron
- **零权限与纯离线**：无需辅助功能或输入监控权限，完全本地运行，零网络请求

---

## 目录

- [系统要求](#系统要求)
- [核心功能](#核心功能)
- [18 种动作与触发条件](#18-种动作与触发条件)
- [46 段原声音效与触发说明](#46-段原声音效与触发说明)
- [菜单栏与设置面板](#菜单栏与设置面板)
- [多显示器、原生光标与隐私设计](#多显示器原生光标与隐私设计)
- [性能与资源占用](#性能与资源占用)
- [构建、安装与诊断](#构建安装与诊断)
- [项目目录结构](#项目目录结构)
- [技术架构要点](#技术架构要点)
- [常见问题](#常见问题)

---

## 系统要求

| 项目 | 要求 |
| :--- | :--- |
| **操作系统** | **macOS 14.0 (Sonoma) 或更高版本**（依赖 macOS 14+ 原生 `NSScreen.displayLink` / `CADisplayLink`、`OSAllocatedUnfairLock` 与现代 AppKit/Metal 能力，不兼容 macOS 13 及更低版本） |
| **处理器架构** | Apple Silicon（M1 / M2 / M3 / M4 系列 `arm64`）与 Intel（`x86_64`）原生通用二进制（Universal Binary） |
| **图形要求** | 支持 Metal 的 GPU（全部可运行 macOS 14.0+ 的 Mac 均原生满足） |
| **系统权限** | 无需辅助功能或输入监控权限；仅启用「开机自启动」时需将应用移至 `/Applications` 目录 |

---

## 核心功能

- **实时 3D 骨骼与贴纸描边渲染**：逐帧解算躯干、脖颈、四肢双骨逆向运动学（IK）、12 节柔性尾巴与颅骨投影五官；通过 Metal Compute 生成平滑有符号距离场（SDF），绘制无限抗锯齿的纯白贴纸外描边、毛色填充、内轮廓分界线及柔和地面投影。
- **8 款萌宠外观自由切换**：不同物种拥有专属骨骼比例、动作曲线、耳朵/斑纹/尾巴渲染、专属原声与叫声气泡：
  - **黑猫**：金黄圆瞳、深灰内轮廓，`MEOW` 气泡，音效音调 `1.06x`；
  - **橘猫**：橘色虎斑（实时曲面投影裁剪），`MEOW` 气泡，音效音调 `0.88x`；
  - **棕狗**：垂耳忠犬比例，`WOOF` 气泡，专属吠叫声库；
  - **巴哥犬**：圆脸宽胸短卷尾，`ARF` 气泡，专属憨萌声库；
  - **腊肠犬**：修长躯干短腿比例，`WOOF` 气泡，专属声库；
  - **金毛**：蓬松长尾与宽阔前胸，`WOOF` 气泡，专属声库；
  - **仓鼠**：圆滚短尾体型，`SQUEAK` 气泡，专属吱叫声库；
  - **灰兔**：长耳与绒球短尾，`THUMP` 气泡，专属跺脚与交互声库。
- **50% ~ 150% 无损等比缩放**：默认 `116%`，支持滑块拖动及悬停鼠标滚轮 / 触控板微调，全程矢量与 GPU SDF 渲染，任意比例边缘锐利无锯齿。
- **桌面毛线球互动**：随时从菜单栏扔出金黄毛线球，支持左键抓取抛掷、多屏边界碰撞反弹、15 节拖尾毛线物理模拟与右键收起；猫咪挥爪时会真实击飞毛线球，并按地面深度自动切换前后遮挡层级。
- **高响应动作手感与弹簧物理弹性**：
  - 点击拍爪作为独立叠加层立即起跳（边走边拍不打断步态，支持连点接力）；
  - 240Hz 子步隐式二阶阻尼弹簧为骨骼姿态注入物理弹性：急转弯自动倾侧并反侧甩尾、加减速前倾贴耳或后坐、动作切换叠加挤压冲量，并伴随偶发抖耳与静坐偷看屏幕等微动态；
  - 剧烈往复摇晃原地演出晕倒摔翻，起身远距追回采用「前 95% 二次爆发加速越来越快 + 最后 50pt 柔和收脚轻停」曲线，且步频随速度动态提速防滑步；
  - 轻柔往复晃动触发开心打呼噜转圈与飘爱心，鼠标远离后自动打断追回。
- **快节奏自主玩耍与 16 套专属道具**：鼠标静止达到「静置互动时长」（默认 `4s`，可在 `2s ~ 10s` 内自定义）后，先舒展伸懒腰再自动进入「自主玩耍」，4 大物种各拥有 4 套多阶段动作与专属贴纸风矢量道具（猫：发条老鼠 / 逗猫棒羽毛 / 毛绒小鱼 / 毛线球；犬：小网球 / 悬空飞盘 / 大骨头 / 弹力球；仓鼠：大瓜子 / 晃动麦穗 / 大核桃 / 小果子；灰兔：蹦跳胡萝卜 / 蒲公英 / 大胡萝卜 / 毛绒球），在毛线球滚动或拖拽期间暂缓触发，且可被任意移动、点击即时中断；达到「静置入睡时长」（默认 `26s`，最低不小于互动时长 + `10s`，上限 `60s`）后柔和收起玩具并入睡。
- **6 种元素动作特效主题**：内置「无」以及闪电、火焰、冰霜、地震、暗影、星尘 6 套手绘贴纸风元素特效，采用固定 64 槽零堆分配粒子模拟，联动拍爪、叫声、摔倒与主题切换爆发，并在端坐、趴下、睡眠与隐藏态自动停发新粒子或清空以节省能耗。

---

## 18 种动作与触发条件

| 动作 | 英文标识 | 触发条件与表现 |
| :--- | :--- | :--- |
| 站立呼吸 | `idle` | 鼠标停下片刻未进入端坐时，站立呼吸、轻摆尾巴并偶尔眨眼、抖耳 |
| 散步 | `walk` | 缓慢或常规速度移动鼠标时，四足交替跟步行走 |
| 奔跑 | `run` | 快速甩动鼠标或眩晕起身后远距追回时，四腿疾驰奔跑 |
| 端坐 | `sit` | 鼠标静止超过 `1.0s` 时，自动端坐下来休息并偶尔偷看屏幕 |
| 自主玩耍 | `play` | 伸懒腰结束后自动触发（需无毛线球滚动或拖拽），按物种轮换 4 套多阶段动作与 16 套专属矢量玩具；移动、点击或操作毛线球即时中断 |
| 加载中 | `loading` | 启动其他应用且系统处于加载忙碌状态时，额头浮现旋转加载圈 |
| 趴下 | `lieDown` | 达到「静置入睡时长」（默认 `26s`，最低不小于互动时长 + `10s`）后，自动柔和收起玩具并蜷缩趴下准备入睡 |
| 打盹睡觉 | `sleep` | 趴下后进入闭眼沉睡，飘起 `Z z` 并在前 14 秒轻柔打呼噜 |
| 唤醒起身 | `wake` | 趴下或沉睡时，移动鼠标超过 `5pt` 或点击即可唤醒起身 |
| 拍左爪 | `pawLeft` | 点击鼠标左键（或触控板轻点）时，挥动左爪快速拍击并泛起扩散环 |
| 拍右爪 | `pawRight` | 点击鼠标右键时，挥动右爪快速拍击 |
| 双爪齐拍 | `pawBoth` | 点击鼠标中键时，双前爪同时高抬齐拍 |
| 晕倒摔翻 | `spinFall` | 剧烈往复摇晃鼠标时，原地转圈仰摔、蚊香眼并头顶冒金星 |
| 打呼噜转圈 | `purr360` | 轻柔往复晃动鼠标时，开心转圈、呼噜波纹与爱心特效 |
| 拖拽拉扯 | `drag` | 长按鼠标左键并拖拽时，双前爪前抵微抬、后腿同步迈步并触发拖拽/松开音效 |
| 静置伸懒腰 | `stretch` | 端坐静止达到「静置互动时长」（默认 `4s`，`2s ~ 10s` 可调）后触发非循环弓背闭眼伸懒腰姿态（静音，`60 Hz` 渲染） |
| 发声 / 叫声 | `meow` | 调节系统音量变化时，抬头张嘴或跃起呼应并按当前物种弹出 `MEOW!` / `WOOF!` / `ARF!` / `SQUEAK!` / `THUMP!` 气泡及对应原声 |
| 翻滚 | `roll` | 滑动鼠标滚轮或触控板双指滚动时，团成一球随滚动方向翻滚 |

---

## 46 段原声音效与触发说明

全部 46 个 `.m4a` 音频由 `Resources/Sounds/manifest.json` 统一管理，采用 `22.05kHz` 单声道 PCM 懒加载解码，随当前宠物物种自动切换专属原声，并在切换物种时自动驱逐旧物种音频缓冲，零额外常驻内存（互斥循环音共享单路变调通道）：

| 物种分组 | 覆盖外观 | 音频构成与触发场景 |
| :--- | :--- | :--- |
| 猫科 | 黑猫（`1.06x`）/ 橘猫（`0.88x`） | 14 段原声：`meow1~4`（调高音量大声喵叫）、`mew1~2`（调低音量/开音轻声咪叫）、`pat`/`pats`（单/双爪拍击常驻微缓冲）、`purr`（开心转圈循环）、`roll`（滚轮翻滚循环）、`sleep`（睡眠前 14 秒轻柔呼噜）、`rub`/`drop`/`fall`（拖拽/松开/晕倒） |
| 犬科 | 棕狗 / 巴哥犬 / 腊肠犬 / 金毛 | 各外观拥有专属吠叫/呜哼叫、开心喘气/撒娇循环、打盹呼噜循环及通用拍爪、翻滚、拖拽、摔倒等交互音效 |
| 仓鼠与灰兔 | 仓鼠 / 灰兔 | 各自专属吱叫或跺脚提醒、开心循环、睡眠与日常交互音效 |

---

## 菜单栏与设置面板

应用在系统右上角菜单栏驻留一只实时渲染的小猫图标：

- **左击图标**：快速暂停 / 启用猫咪（暂停时图标半透明并立即恢复原生鼠标箭头）。
- **右击图标**：弹出精简 4 项菜单：**暂停猫咪 / 启用猫咪**、**扔出毛线球 / 收起毛线球**、**设置…**（`⌘,`）、**退出 Cat Cursor**（`⌘Q`）。
- **全局快捷键**：`⌃⌥⌘C`（`Ctrl + Option + Command + C`）随时快速暂停或启用猫咪。

纯 AppKit 卡片式设置面板支持 **跟随系统 / 浅色 / 暗黑** 三态主题切换（实时动态重绘，零闪烁），包含 4 个标签页：

1. **通用**：启用猫咪、开机自启动（基于 `SMAppService`，需移入 `/Applications` 目录）、全局快捷键提示、**主题**（跟随系统 / 浅色模式 / 暗黑模式三态胶囊开关）、隐藏原生鼠标箭头、**打字避让二态模式**（关闭 / 半隐身；打字时原地平滑淡至 `45%` 半透明并放行原生光标与 I-beam，不打断动作或睡眠，移动 `>2pt`/点击/滚轮/长按恢复）、全屏应用时自动暂停（`0 Hz`）、**挂机与作息**（静置互动时长 `2s ~ 10s`、静置入睡时长最低 `互动 + 10s` 至 `60s`）。
2. **外观**：
   - 独立 Metal 实时展示舞台（接入二阶弹簧物理，每 **30 秒**随机不重复轮播全部 **18 个动作**，演示「自主玩耍」时自动轮播当前物种的 4 种专属玩具并在左上角显示玩具名，点击画布可立即切换下一个，下方实时显示当前动作的触发条件说明）；
   - **动态全动作切换矩阵**，点击任意按钮立即演示该动作 30 秒（发声动作按钮文案随当前物种动态切换）；
   - 8 款萌宠外观选择卡片（黑猫 / 橘猫 / 棕狗 / 巴哥犬 / 腊肠犬 / 金毛 / 仓鼠 / 灰兔，按 Tab 懒加载）；
   - **元素特效** 7 选 1 主题选择器（无 / 闪电 / 火焰 / 冰霜 / 地震 / 暗影 / 星尘），切换即时触发爆发预览；
   - `50% ~ 150%` 缩放滑块（支持拖动、悬停滚轮微调与一键重置 `116%`）；
   - 切换离开「外观」页、最小化或窗口被其他应用完全遮挡时，预览画布自动 **0 Hz 停帧**并释放显存。
3. **音效**：音效开关、音量滑块（支持滚轮微调 `0% ~ 100%`）、默认关闭的**挂机玩耍音效**独立开关（关闭态零唤醒音频引擎），按当前选定物种动态展示对应的音效分组说明（拖拽音效分组已同步为「拖拽」）与实时试听按钮（切换物种时自动驱逐旧物种缓冲）。
4. **关于**：动态渲染应用徽标、版本号、架构与隐私声明。

---

## 多显示器、原生光标与隐私设计

- **多显示器与异构 DPI 无缝切换**：
  - 按需懒创建当前活跃屏的紧致 `CatPanel` 槽位（不预热副屏），非活跃副屏闲置 `60s` 或进入暂停/全屏/锁屏后彻底销毁释放 IOSurface；
  - 针对异构 DPI 共享接缝自动钳制窗口边界，并由着色器 `viewScale` 精确反向补偿偏移，猫脚底世界坐标零脱离；
  - 切换显示器后 `60ms` 异步防抖重绑 `CADisplayLink`，适配不同屏幕的刷新率（最高 `120Hz` ProMotion）与缩放比例。
- **原生光标智能隐藏与语义回显**：
  - 启用隐藏原生箭头时，通过单屏零内容透明宿主窗与紧致圆点/语义光标子层定位（与猫咪同一 `CATransaction` 原子呈递，日常移动 0 次 `setFrameOrigin` IPC）；遇到文本输入（I-beam）、手型链接、窗口缩放等语义光标时，按所在屏幕真实 `backingScaleFactor` 自动抓取回显；
  - 检测到远程桌面软件接管鼠标或浮窗被系统界面遮挡时自动安全交还原生光标，物理鼠标恢复操作后自动无缝接回；
  - 自动过滤 macOS「摇动鼠标指针以定位」放大箭头并节流，避免大位图拷贝；遇第三方应用抢占光标时自动退避避免闪烁；
  - 退出或捕获 `SIGTERM` / `SIGINT` 信号时必恢复系统原生鼠标箭头。
- **零权限与隐私保护**：
  - 不使用 `CGEventTap`，不请求辅助功能（Accessibility）或输入监控（Input Monitoring）权限；
  - 「打字避让（关闭 / 原地半隐身）」仅读取系统键盘按下事件计数，绝不读取、记录或上传任何按键内容。

---

## 性能与资源占用

以下数据采集自 macOS `27.2.1`（`arm64`，双屏：内建 Retina 120Hz + 外接 2560×1440 75Hz）：

| 指标 | 实测值 | 机制说明 |
| :--- | :--- | :--- |
| 应用二进制体积 | **`3.9 MB`**（Universal `arm64 + x86_64`） | 离线预编译 `default.metallib` 仅 `62 KB`；纯 Swift + AppKit，零重型框架 |
| 常驻物理内存（Footprint） | 静置稳态约 **`27.0~30.1 MB`**（`IOAccelerator 3.7~4.0 MB`、`IOSurface 384 KB`） | `SpeciesScratch` 复用池、固定 64 槽零堆分配特效池与切物种音频驱逐；实机 `leaks` 为 **`0 bytes`** |
| 桌面静置 / 后台轮询 | 静置 CPU **`0.0%`**，深睡稳态 `5 Hz` | 默认关闭全屏暂停且无弹窗时，后台 WindowServer 轮询自动 **`0 Hz` 挂起**（零周期性 IPC），活跃期关闭全局 `.mouseMoved` 监听 |
| GPU Compute 管线 | **`3 Pass`** | `160×160` 预处理支撑表 + 三档双边滞回网格 + `16×16` 线程组融合平滑卷积（Pass 3 共享内存单次读纹理削减 54.5% 带宽）+ 单次管线/缓冲绑定 + 主线程 GPU 拥堵退避保护 |
| 睡眠 / 锁屏 / 全屏能耗 | **`5 Hz / 0 Hz`** | 深度睡眠降至 `5Hz`（带 `0.3s` 降档滞回）；锁屏与全屏应用彻底停帧并摘除监听；`allowsNextDrawableTimeout = true` 防主线程无限等待 |
| 音频内存与后台唤醒 | 空闲 **`0 Hz` 零唤醒 + `25s` teardown** | `22.05kHz` 单声道直连 `mainMixerNode` 懒加载；按需 `fadeTimer` 淡变完即挂起，`DispatchWorkItem` 三段式 `1.5s` `pause()` / `10s` `stop()` / `25s` 彻底释放引擎，切物种驱逐旧缓冲 |
| 自动化回归测试 | **`133 / 133 PASS`** | 覆盖 8 物种、18 动作、16 套专属玩具、6 种元素特效与省电清槽、弹簧物理、打字半隐身与停敲轮询、单帧 solve `~53 µs` 与顶点预算、46 段原声、`default.metallib` macOS 14.0+ 兼容头校验、`stopAll` 取消挂起叫声、GPU 拥堵退避、默认全屏关 0Hz 挂起、120Hz 推球同帧原子落位、伸懒腰 60Hz 节能与多屏拓扑 |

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
# 运行全部 133 项核心逻辑、多物种、并发安全、能耗与物理回归测试
"build/Cat Cursor.app/Contents/MacOS/CatCursor" --logictest
"build/Cat Cursor.app/Contents/MacOS/CatCursor" --selftest

# 导出 8 方向双猫轮廓与条纹视觉验收图（1920×480）
"build/Cat Cursor.app/Contents/MacOS/CatCursor" --sheet-dump /tmp/cat_sheet.png

# 导出全 18 动作与特效视觉验收图
"build/Cat Cursor.app/Contents/MacOS/CatCursor" --actions-dump /tmp/cat_actions.png

# 导出 4×4 物种专属玩具视觉验收图
"build/Cat Cursor.app/Contents/MacOS/CatCursor" --toys-dump /tmp/cat_toys.png

# 导出 6 种元素动作特效主题视觉验收图
"build/Cat Cursor.app/Contents/MacOS/CatCursor" --fx-dump /tmp/cat_fx.png
```

---

## 项目目录结构

```text
cat-cursor/
├── build.sh                                # 构建脚本（离线 metallib、Universal、签名公证、DMG）
├── Resources/
│   ├── AppIcon.icns                        # 全套 10 尺寸 macOS 应用图标
│   ├── Info.plist                          # Bundle 元信息（LSUIElement=true, min macOS 14.0）
│   └── Sounds/                             # 46 段 .m4a 原声音效与 manifest.json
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
│   │   ├── DiagnosticsRunner.swift         # 离线导图、静态头像预渲染与 133 项自动化回归测试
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
│   │   ├── ScreenPanelManager.swift        # 多屏元数据缓存与按需懒建/60s 闲置销毁
│   │   ├── PointerOverlay.swift            # 单屏零内容宿主窗、光标退避与同帧语义光标回显
│   │   └── OverlayCoordinator.swift        # 多屏调度、同帧原子事务呈递、0.3s 滞回与 5Hz 深睡
│   ├── Physics/
│   │   ├── Follower.swift                  # 18 动作状态机、摇晃识别、打字半隐身、拍爪叠加层与软弹性跟随
│   │   ├── PoseDynamics.swift              # 240Hz 子步隐式二阶阻尼弹簧物理弹性模拟
│   │   ├── ElementFXSim.swift              # 固定 64 槽零堆分配元素粒子局部坐标模拟器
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
│       ├── SpeciesConfig.swift             # 8 款外观色板、骨骼维度与物种规格配置
│       ├── SpeciesVectorOps.swift          # 多物种通用矢量几何与共享复用缓冲工具
│       ├── SpeciesCanine.swift             # 犬科（棕狗/巴哥/腊肠/金毛）骨骼与外观特征
│       ├── SpeciesCanine+Clips.swift       # 犬科专属动作曲线扩展
│       ├── SpeciesHamster.swift            # 仓鼠专属骨骼、动作与外观特征
│       ├── SpeciesRabbit.swift             # 灰兔专属骨骼、动作与外观特征
│       ├── Pose.swift                      # 骨骼姿态数据结构与插值
│       ├── Clips.swift                     # 18 个动作关键帧（扁平连续存储）、4 套玩耍脚本与精确 legCycle
│       ├── SkeletonSolver.swift            # 3D 骨骼 IK、尾巴递推、椭球投影与特征值阴影
│       ├── SkeletonSolver+Stripes.swift    # 橘猫虎斑条纹丝带
│       ├── SkeletonSolver+Face.swift       # 颅骨投影五官、加载圈与矢量三角化
│       ├── VectorFXBuilder.swift           # 星星、Z z、爱心、呼噜波纹、拍击线与叫声气泡构建
│       ├── ToyFXBuilder.swift              # 4 大物种 × 4 玩具 = 16 套贴纸风矢量道具构建
│       └── ElementFXBuilder.swift          # 6 种元素动作特效手绘贴纸风图元构建
└── docs/
    ├── ARCHITECTURE.md                     # 架构设计文档
    ├── ASSET_SPEC.md                       # 视觉与音频规格文档
    ├── IMPLEMENTATION_PLAN.md              # 分阶段实施文档
    └── superpowers/specs/
        └── 2026-12-29-alive-actions-and-fx-design.md  # 动作手感、专属玩具与元素特效设计文档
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
  - 菜单栏、外观卡片与关于页头像在构建期离线预渲染为 24 张静态 PNG（8 款外观 × status / card / about）打包至 `Resources/Avatars/`，暂停态（`enabled=0`）全程零触碰 Metal 框架。

---

## 常见问题

**Q：设置面板里的「开机自启动」打开后提示失败怎么办？**
请将 `Cat Cursor.app` 移动到 `/Applications` 目录后再开启该开关；macOS 的 `SMAppService` 仅支持从标准应用目录注册登录项。

**Q：不想隐藏系统默认鼠标箭头，可以只留一只小猫伴随吗？**
可以。在菜单栏右击小猫 → **设置…** → **通用**，关闭 **隐藏原生鼠标箭头** 即可切回原生光标伴随模式；也可以随时按 `⌃⌥⌘C` 暂停/启用。

**Q：玩全屏游戏或看全屏视频时想让猫咪完全不占性能怎么办？**
在 **设置…** → **通用** 中开启 **全屏应用时自动暂停**，检测到全屏普通窗口后应用会自动停帧至 `0 Hz` 并恢复原生光标，退出全屏后自动恢复。

**Q：在没有安装 `MetalToolchain` 的 Mac 上能否正常构建？**
可以。`build.sh` 会自动检测环境；安装 `MetalToolchain` 时强制锁定 `-mmacosx-version-min=14.0` 生成兼容 macOS 14.0+ 的 `default.metallib`（`MTLB 2.7`），并始终随包附带 `Shaders/` 源码作为双保险运行时编译回退。
