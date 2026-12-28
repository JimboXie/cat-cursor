# Cat Cursor (macOS) 实施与演进记录

本文档记录 `Cat Cursor` 的分阶段研发里程碑、多轮红队对抗性审计结果与回归验收标准。

---

## 阶段里程碑

| 阶段 | 核心产出 | 状态 |
| :--- | :--- | :--- |
| **Phase 0** | 仓库初始化、工具链核查与技术架构文档落盘 | 已完成 |
| **Phase 1** | 构建脚本、离线 `.metallib`、音频打包与透明紧致浮窗底座 | 已完成 |
| **Phase 2** | 3D 骨骼引擎、双猫配置与 Metal GPU SDF 渲染器 | 已完成 |
| **Phase 3** | 16 动作状态机、零权限输入追踪与全 GPU 矢量特效 | 已完成 |
| **Phase 4** | 光标隐藏与语义回显、毛线球互动、CoreAudio 音量监听与 14 段音效引擎 | 已完成 |
| **Phase 5** | 纯 AppKit 卡片式设置面板、跟随系统/浅色/暗黑三态主题、应用图标 | 已完成（已发布 `v0.1.2`） |
| **Phase 6** | 多轮红队深度对抗性审计与性能/内存/架构持续收敛 | 持续迭代中（Round 12 收尾） |

---

## 关键工程收敛（Round 6 ~ Round 12）

1. **渲染与显存**：
   - `3-Compute-Pass` 融合管线（`sdf_precompute_supports` → `sdf_build_parts` → `sdf_postprocess_fused`）+ 16B `VectorVertex` + 共享环形 `MTLBuffer`；
   - `CatRenderer` 统一在 `purgeState.withLock` 原子临界区内管理共享缓冲 `.empty/.nonVolatile` 与槽位借出，彻底消除跨线程踩踏；引入轻量 `RenderGate` 隔离后台 `renderQueue` 与 AppKit 对象，避免跨线程析构；
   - 构建期离线预渲染 4 张静态头像 PNG 至 `Resources/Avatars/`，暂停态（`enabled=0`）全程零触碰 Metal 栈（`Footprint 16 MB`、`0.0% CPU`、`IOSurface` 全归零）；
   - `ScreenPanelManager` 取消副屏预热，活跃屏切换与暂停/全屏/锁屏及副屏闲置 10s 后彻底销毁 `CatPanel`；`CatPreviewMetalView` 复用 `WeakDisplayLinkProxy` 并按 Tab 懒建即毁。
2. **正确性与并发安全**：
   - `WindowStateProbe` 使用 `Int32` + `.sInt32Type` 解析 `kCGWindowLayer`，配合 CG 坐标系 `origin` 归属与 `layer == 24` 系统菜单栏检测，准确区分刘海屏真全屏、自动隐藏 Dock 普通最大化与异构大屏撞尺；
   - `SystemVolumeWatcher` 采用 C 函数指针监听与 `OSAllocatedUnfairLock` 全局弱引用注册表，原子 `start()`/`stop()` 零残留零主线程 IPC；
   - `SoundEngine` 彻底解除 `Preferences` 反向依赖，改为按需 `fadeTimer`（稳态/短音期 `0 Hz` 唤醒）+ 三段可取消 `DispatchWorkItem`（`1.5s pause / 10s stop / 25s teardown`）；路由变更校验来源引擎后立即 teardown，启动/缓冲加载失败路径同样确保回收不滞留，并补齐失败路径 `shortNodes` 越界保护、移除对已卸载 `eng` 的赋值与试听早退音量恢复；
   - `PointerOverlay.computeSignature` 固定按 1x 提取代表图像并计算 64-bit FNV-1a 哈希，彻底消除跨 DPI/合盖失配与 11 款系统光标签名碰撞，并修复 `0.25s` 超时击穿高速/静止门控；
   - `OverlayCoordinator` 移除 `Preferences.shared` 默认依赖、接缝钳制 `abs(shiftPt) > 0.5` 强制紧贴防裁切、打字全透明 2Hz 快捷路径精确归零 `CatPanel.alphaValue`（触发 WindowServer 整层剔除）并终止 `.sleep`/`.purr360` 音频循环；`Follower.reset` 完整清零 `typingHidden`/`typingAlpha`/`shrinkFactor` 等全部瞬态字段，且关闭 `hideTyping` 开关即刻退出打字隐身；
   - `YarnPhysics` 以物理 `frame` 判定多屏共享接缝穿透（免疫菜单栏/Dock 间隙）与点到矩形最短距回退，`YarnPanel` 静止缩放同步重定位窗口防中心漂移。
3. **CPU / IPC 减负**：
   - `OverlayCoordinator` `±14pt` 窗口滞回死区、`0.3s` 降档滞回与 `5 Hz` 深睡 `shrinkToBaseline()`；
   - `InputMonitor` 拆分按需 `.mouseMoved` 监听并在全屏暂停态摘除全部监听；
   - 设置面板滑块仅更新内存 + `150ms` 防抖落盘，退出前统一 `flushPendingPreferences()`，并增 `previewSessionToken` 防旧试听回调误复位。

---

## 自动化验证门槛

- Universal 构建（`arm64 + x86_64`）：`./build.sh --universal --install`，必须 0 警告并通过 `codesign --verify`。
- 全量回归测试：`"build/Cat Cursor.app/Contents/MacOS/CatCursor" --logictest`（及 `--selftest`），**67 / 67 PASS**。
- 视觉验收图导出：`--actions-dump` 与 `--sheet-dump` 输出并人工检查轮廓、融合边界、条纹与五官无畸变。
- 运行态活体采样：采集 `top`、`footprint`、`lsof`、`sample` 及双次 `leaks`，核验零泄漏与低功耗指标。
