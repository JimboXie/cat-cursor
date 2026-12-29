# 设计文档：Cat Cursor 灵活动作、自主玩耍与元素特效系统

- **日期**：2026-12-29
- **状态**：已批准（分 3 阶段里程碑推进）
- **适用范围**：全部 8 款内置萌宠外观（黑猫、橘猫、棕狗、巴哥犬、腊肠犬、金毛、仓鼠、灰兔）

---

## 1. 目标、非目标与核心约束

### 1.1 目标
在不破坏现有 8 款萌宠特色、极低内存占用与高流畅度的前提下，分 3 个里程碑落地 4 类动态交互体验升级：
1. **日常手感与微生命力**：拆分独立拖拽拉扯（`.drag`）与静置自发伸懒腰（`.stretch`），补齐待机偶发抖耳、静坐偷看屏幕、连按音量键跳过气泡弹出前摇，并将打字避让升级为三选一（关闭 / 侧移观看 / 透明隐身）；
2. **物理弹性质感**：为全部 8 种外观接入独立二阶阻尼弹簧惯性层（`PoseDynamics`），提供急转弯倾侧甩尾、加减速挤压拉伸/贴耳及动作切换弹性冲量；
3. **挂机快节奏自主玩耍（`.play`）**：共享 4 套多阶段动作骨架 × 4 大物种专属道具（猫 / 犬 / 仓鼠 / 灰兔），演完 1 轮后平滑入睡回归 5Hz 极低功耗；
4. **6 种元素动作特效主题**：外观设置页可选（默认关闭，支持闪电 / 火焰 / 冰霜 / 地震 / 暗影 / 星尘），绑定奔跑、拍爪、叫声、眩晕摔倒与活跃期微逸散。

### 1.2 非目标与反目标（Anti-goals）
- 绝不新增全屏透明 Metal 窗口或常驻离屏大纹理；
- 绝不破坏现有 7 层无环 DAG 依赖方向（`Common → Rig → Physics → Renderer → Audio → Overlay → App`）；
- 绝不在深睡 `5Hz`、打字隐身 `2Hz` 或特效关闭态引入额外 CPU/GPU 唤醒或每帧堆分配；
- 绝不破坏现有 8 物种专属骨骼、垂耳重力防穿地、仓鼠鼓腮（`hamCheek`）及灰兔耳尖（`rabTip`）语义；
- 绝不改变既有用户 `catcursor.enabled` 状态，且所有改动均须守住既有回归用例零退化。

---

## 2. 架构方案选择

### 2.1 方案 A（已选定）：全内置统一矢量管线
- **做法**：弹簧物理、拖拽/伸懒腰、4 物种原地玩具、6 种元素特效全部复用现有 `260×260 pt` 宠物局部画布与 `CatRenderer` 前后双层矢量缓冲（`backFXVertices` / `frontFXVertices`）。
- **优势**：零新增窗口与全屏显存，多屏零同步负担，关闭特效零开销，且设置页 `CatPreviewMetalView` 自动与桌面 100% 同源预览。
- **边界应对**：道具相对四爪偏移定位，粒子距画布安全边界 `75%~95%` 自动软淡出防硬切；`maxUnifiedVerts` 在 M3 阶段仅上调至 `24576`（约 +256KB 共享缓冲）。

### 2.2 方案 B（未采纳）：双层混合渲染
- **做法**：元素特效另起全屏透明粒子窗口以支持跨屏超长拖尾。
- **淘汰原因**：会增加整屏透明合成显存、WindowServer 带宽、多屏层级协调复杂度以及预览窗双路径维护成本，与本应用极致轻量的核心定位冲突。

---

## 3. 七层分层设计与核心数据结构

| 模块层级 | 核心新增 / 变更内容 |
| :--- | :--- |
| **Common** (`SharedTypes.swift`) | • M1：新增 `TypingAvoidanceMode`（`.off` / `.stepAside` / `.hide`）；`OverlayPreferencesProviding` 新增 `typingAvoidance`（保留只读/兼容属性 `hideTyping`）。<br>• M2：新增 `PlayToyKind`（`.pounce` / `.bat` / `.kick` / `.bounce`）、`PlayRenderState`（`toy` / `time` / `show` / `heading`）。<br>• M3：新增 `ElementFXTheme`（`.none` / `.lightning` / `.fire` / `.frost` / `.quake` / `.shadow` / `.stardust`）、`ElementParticle`（紧凑值类型，固定 64 槽）。<br>• M2 音频快照：新增 `idlePlaySoundEnabled`。 |
| **Rig** (`Clips.swift`, `Species*.swift`, `ToyFXBuilder.swift`, `ElementFXBuilder.swift`) | • M1：`ClipId` 新增 `.drag`（共 17 动作）。原 `.stretch` 的 `liftY` 与犬/兔拖拽覆盖整体迁至 `.drag` 并融合后腿行走步态；新 `.stretch` 为 `1.3s` 非循环静置弓背闭眼伸懒腰。<br>• M2：`ClipId` 新增 `.play`（共 18 动作）。4 套多阶段骨骼脚本（蓄力扑跳 `5.4s` / 抬头挥爪跃扑 `4.0s` / 翻肚皮抱怀蹬腿 `6.0s` / 原地轻拍弹跳 `4.5s`）+ `ToyFXBuilder.swift` 16 套物种专属矢量道具（按 3D 深度分流 `backOut` / `frontOut`）：<br>&nbsp;&nbsp;- 猫：发条老鼠 / 逗猫棒羽毛 / 毛绒小鱼 / 毛线球<br>&nbsp;&nbsp;- 犬（4 款共用）：小网球 / 悬空飞盘 / 骨头 / 弹力球<br>&nbsp;&nbsp;- 仓鼠：大瓜子 / 晃动麦穗 / 大核桃 / 小果子<br>&nbsp;&nbsp;- 灰兔：蹦跳胡萝卜 / 蒲公英 / 大胡萝卜 / 绒球<br>• M3：`ElementFXBuilder.swift` 在 `theme == .none` 时 O(1) 短路；开启后绘手绘贴纸风 6 元素矢量图元，距画布边缘 `75%~95%` 软淡出防硬切。 |
| **Physics** (`PoseDynamics.swift`, `ElementFXSim.swift`, `Follower.swift`) | • M1：`PoseDynamics.swift` 作用于 `adaptPose` 之前的 `rawPose` 白名单空间字段（240Hz 子步隐式弹簧），注入急转弯倾侧/甩尾（`turnRate`）、加减速前倾贴耳/后坐（`push`）及动作切换 `squash` 冲量。绝对不触碰 `root.{x,z,yaw,pivotY}`、`leg*.curl`、`ear*.{gravity,floor}`、`tail.{wave,phase,ground}`、`eyes`、`mouth`、`spinner`、`shadow`、`fx`、`hamCheek`、`hamNose`、`rabTip`、`rabNose`。`.roll`/`.spinFall`/`.purr360` 绕圈角直通防回抽；深睡或 `animDt > 0.08` 低频态自动收敛直通；支持 `snap(to:)` 归零防闪跳。<br>• M1：`Follower.swift` 接入 `.drag` / 自动 `.stretch`、抖耳（`2.5~6.0s` 轻抖 `0.25s`）、静坐看屏幕、连按音量 `meowTimer > 0.13` 跳过前摇、`TypingAvoidanceMode` 三态完整闭环。<br>• M2：`Follower.swift` 接入快节奏挂机 `.play` 与 `yarnPresent` 互斥。<br>• M3：`ElementFXSim.swift` 64 槽零堆分配局部坐标模拟器（世界位移反向推入产生尾流）；仅 `.idle`/`.play` 允许偶发微逸散，`.sit`/`.lieDown`/`.sleep`/`.stepAside`/`.hide` 禁止新发，进 `.hide` 立即清槽。 |
| **Renderer** (`CatRenderer.swift`) | • M1/M2：零改动，保持单层 3-Pass GPU SDF 架构。<br>• M3：仅将 `maxUnifiedVerts` 从 `16384` 上调至 `24576`（约 +256KB 共享缓冲）。 |
| **Audio** (`SoundEngine.swift`) | • M1：拖拽音效 `rub` / `drop` 从 `.stretch` 改绑 `.drag`，自动静置 `.stretch` 静音。<br>• M2：新增轻量挂机玩耍节拍音效入口，受设置页独立开关与总音效/音量共同控制（默认关闭）。 |
| **Overlay** (`OverlayCoordinator.swift`, `PointerOverlay.swift`) | • M1：`PointerOverlay` 区分 `.hide`（双隐）与 `.stepAside`（调用 `SystemPointer.show()` 放行原生光标与 I-beam，自绘光标透明防双光标）。`.drag`/`.stretch` 保持流畅帧率；`.stepAside` 侧位端坐停稳落 `20Hz`，停敲入睡落 `10Hz → 5Hz`。<br>• M2：`.play` 期间维持流畅帧率，结束入睡回落 `10Hz → 5Hz`。<br>• M3：仅粒子活跃时帧率封顶 `60Hz`，耗尽即回落低频。 |
| **App** (`Preferences.swift`, `SettingsWindowController+Tabs.swift`, `SettingsUIKit.swift`, `CatPreviewView.swift`) | • M1：`Preferences` 新增 `typingAvoidance`（键 `catcursor.typingAvoidance`；首次迁移：无新键且旧 `hideTyping == false` → `.off`，其余统一默认升级为 `.stepAside`）。「通用」页升级为三态胶囊选择器；「外观」页动作按钮网格改为动态多行；「音效」页试听按钮「伸展」改名「拖拽」；「关于」页动作数动态化；`CatPreviewMetalView` 接入 `PoseDynamics`。<br>• M2：「音效」页新增「挂机玩耍音效」开关（默认关闭）；预览页支持 `.play` 4 种专属玩具轮播并在角标展示具体玩具名。<br>• M3：「外观」页新增「动作特效」主题选择器（默认关闭 + 6 元素），预览舞台实时同步。 |

---

## 4. 关键状态机与行为闭环

### 4.1 挂机节奏闭环
- **M1 阶段**：静止 `1.0s` → `.sit` 端坐 → 约 `4.2s` 自动伸一次懒腰（`.stretch` `1.3s` 播完回 `.sit`）→ 约 `8.0s` 平滑进入 `.lieDown` → `.sleep`（`10Hz → 5Hz`）。任何唤醒位移、点击、滚轮、拖拽或新打字立即打断 `.stretch`。
- **M2 完整节奏**：静止 `1.0s` → `.sit` → 约 `4~5s` 时（且 `!yarnPresent`）随机伸懒腰或进入 `.play`（随机 4 选 1 玩 `12~16s` 演完 1 轮）→ 总静置满 `25~30s` 且当前轮次结束后平滑入睡回归 `5Hz`。

### 4.2 打字侧移观看（`.stepAside`）完整闭环
1. **深睡保护**：若宠物已处于 `.lieDown` 或 `.sleep`，打字绝不唤醒、绝不侧移，保持低频安心睡觉；
2. **清醒侧移**：检测到 `keyPresses > 0 && idleDuration > 0.3` 后锁存 `typingAnchorPos`，在当前屏幕内向距屏幕中心更宽裕的一侧偏移 `125 * effScale`（夹紧距屏幕边缘至少 `70pt` 防裁切），宠物以正常步态走到侧位面向光标端坐，并放行系统原生光标 / I-beam；
3. **持续打字抑制**：每 `0.5s` 轻量检测按键计数刷新活跃时间，持续抑制 `.stretch` / `.play` / `.sleep`；
4. **停敲自然挂机**：停敲键盘满 `3.0s` 后留在侧位不动，解除挂机抑制，自然进入「伸懒腰 / 玩耍 → 睡觉」流程；
5. **随时归位**：移动超过 `2.0pt`（或达唤醒阈值）、点击、拖拽或滚轮时立即退出侧移回归追随。

---

## 5. 3 阶段里程碑与验收标准

1. **里程碑 1 · 手感、物理弹性与打字三态**
   - 范围：`.drag` / `.stretch` 拆分与音频改绑、微动作（抖耳 / 看人 / 连按音量）、`PoseDynamics` 弹簧与转向/加减速惯性、`TypingAvoidanceMode` 三态与迁移、通用页三选一与外观页动态动作网格。
   - 验收：全 8 物种 × 全 17 动作压测零 NaN 且未超上限；垂耳/鼓腮/兔耳无穿模无回归；打字三态与睡眠态闭环通过；既有全部 + 新增测试 100% PASS；实机内存与节能达标。
2. **里程碑 2 · 8 物种快节奏自主玩耍**
   - 范围：快节奏挂机状态机（`1s 坐 → 4~5s 伸/玩 → 25~30s 睡`）、`yarnPresent` 互斥、`.play` 4 套骨骼脚本 × 16 套道具 `ToyFXBuilder`、音效页「挂机玩耍音效」开关、预览页 4 玩具轮播。
   - 验收：8 外观 × 4 玩具在桌面与 `192pt` 预览窗均无越界硬切与明显穿帮；玩完 1 轮准时回落 `5Hz` 深睡。
3. **里程碑 3 · 6 种元素动作特效主题**
   - 范围：`ElementFXTheme`、`ElementFXSim`（64 槽零堆分配）、`ElementFXBuilder`（6 主题手绘矢量图元 + 边缘软淡出）、`maxUnifiedVerts = 24576`、外观页特效选择器与预览联动。
   - 验收：关闭特效零损耗；深睡/打字端坐零高低频唤醒乒乓；实机零泄漏、内存与 CPU 达标。

---

## 6. 已确认的工程默认决策

1. **`PoseDynamics` 挂在 `adaptPose` 之前（`rawPose` 白名单字段）**：犬类垂耳重力与防穿地自然跟随弹簧后的头身姿态，仓鼠/灰兔自动按体型缩放摆幅，零污染 `hamCheek` / `rabTip`，守住既有基线。
2. **单层 SDF 零改 Shader + 画布安全盒软淡出**：不拆多 Pass、不动态放大窗口，靠调准道具相对四爪坐标 + 粒子距画布边缘 `75%~95%` 柔和淡出，同时适配桌面 `260×260` 与预览窗 `192pt` 高度。
3. **元素特效“静止微逸散”仅在 `.idle` / `.play` 触发**：`.sit` / `.sleep` / `.stepAside` / `.hide` 禁止新发粒子，残留粒子播完即落低频（活跃期封顶 `60Hz`），杜绝省电态乒乓唤醒。
4. **桌面手动投放毛线球时自动抑制内置 `.play`**：避免屏幕同时出现两颗毛线球。
5. **音效页新增的「挂机玩耍音效」开关默认关闭**：避免专注看屏或开会时桌面突然发声，需听时一键开启。
