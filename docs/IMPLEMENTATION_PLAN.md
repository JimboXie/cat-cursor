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
| **Phase 6** | 多轮红队深度对抗性审计与性能/内存/架构持续收敛 | 持续迭代中（Round 7 收尾） |

---

## 关键工程收敛（Round 6 ~ Round 7）

1. **渲染与显存**：
   - 将 SDF 后处理压缩为 `3-Compute-Pass`（`sdf_precompute_supports` → `sdf_build_parts` → `sdf_postprocess_fused`），并使用虚拟边界坐标钳制确保与多 Pass 卷积严格等价；
   - `VectorVertex` 压实为 16 字节对齐，4 组顶点合并至单共享环形 `MTLBuffer`；
   - `CatRenderer` 统一使用 `.empty` 退页管理私有纹理与共享缓冲，`completedHandler` 仅在确实存在回收需求且全槽空闲时唤醒 `renderQueue`；`renderToCGImage` 转为静态无状态方法，完成后全量临时资源显式标 `.empty`；
   - `ScreenPanelManager` 取消副屏预热，活跃屏切换与暂停/全屏/锁屏及副屏闲置 10s 后彻底销毁 `CatPanel` 释放 IOSurface；设置预览画布在离页、最小化、遮挡与移出窗口时即刻销毁。
2. **正确性与并发安全**：
   - 修复 `WindowStateProbe` 在 64 位 macOS 上以 `.intType` 读取 32 位 `kCGWindowLayer` 导致高 32 位残留、菜单缩身与全屏自动暂停失效的问题，改为 `Int32` + `.sInt32Type`；
   - 将 `SystemVolumeWatcher` 由 Swift Block API 重构为 C 函数指针 `AudioObjectAdd/RemovePropertyListener` + `OSAllocatedUnfairLock` 全局弱引用表，`stop()` 全异步派发零主线程 IPC；
   - 全仓 `os_unfair_lock` 迁至 `OSAllocatedUnfairLock`；
   - `SoundEngine` 移除冗余 `masterMixer` 与 `Preferences` 反向依赖，改为不可变 `AudioSettingsSnapshot`，按 `file.framePosition` 切片单次重采样，修复冷启动前采样 `now` 截断与短音槽位 `playToken` 误停，禁用/`stopAll` 立即 teardown 并支持 60s 延迟彻底释放引擎；
   - 恢复 `Clips.legCycle` 精确 `pow` 曲线并拍平 `KeyframeTrack`；`Follower` 解耦物理 `dt` 与动画 `animDt`、`hitRings` 正序压缩、`spinFall` 清 `pawQueue`、静止微抖不重置 `idleDuration`。
3. **CPU / IPC 减负**：
   - `OverlayCoordinator` 增加 `±14pt` 窗口滞回死区、低频切换 `0.3s` 滞回与 `5 Hz` 深睡 `shrinkToBaseline()`；
   - `InputMonitor` 拆分按需 `.mouseMoved` 监听并在全屏暂停态摘除全部监听；
   - `PointerOverlay` 缓存 `mainDisplayID`、增加 `1.5s` 节流与 `5s / 4 次` 退避、±20pt 滞回、`cursorSeed` `65ms` 限频与 `24` 条缓存上限；
   - 设置面板滑块改为仅更新内存 + `150ms` 防抖落盘，增加试听 `previewSessionToken` 防旧回调误复位按钮。

---

## 自动化验证门槛

- Universal 构建（`arm64 + x86_64`）：`./build.sh --universal --install`，必须 0 警告并通过 `codesign --verify`。
- 全量回归测试：`"build/Cat Cursor.app/Contents/MacOS/CatCursor" --logictest`（及 `--selftest`），**56 / 56 PASS**（覆盖全部 16 动作、14 音频、并发锁压测、`WindowStateProbe` `Int32` 解析、`SystemVolumeWatcher` 零泄漏、`CatRenderer` 回收状态机、`SoundEngine` teardown、`Clips` 精确 `pow`、`Follower` 5Hz `animDt` 与微抖、`ScreenPanelManager` 不预热副屏、`Preferences` 内存暂存防抖及试听令牌防护）。
- 视觉验收图导出：`--actions-dump` 与 `--sheet-dump` 输出并人工检查轮廓、融合边界、条纹与五官无畸变。
- 运行态活体采样：采集 `top`、`footprint`、`lsof`、`sample` 及双次 `leaks`（间隔 10s），核验热点消退与零泄漏增量。
