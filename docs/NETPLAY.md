# 联机（局域网）设计计划

> 记录时间：2026-12-12 · 状态：**设计冻结中，未动代码** · 下次开工从「下一步」开始
> 目标形态：CS 模式 —— 房主 = 服务器（唯一权威），客户端只上行输入、下行渲染。

---

## 0. 已经定下来的前提

| 决策 | 结论 | 理由 |
|---|---|---|
| 权威模型 | 服务器跑唯一一份 sim，客户端瘦 | 引擎所有规则已集中在 `game.gd` 一个进程里 |
| 客户端跑物理 | **不跑**，只渲染 | 避免双端物理不一致 |
| 局域网延迟 | RTT 1–5ms，**不做预测/回滚/延迟补偿** | 这三块是联机最贵的部分，LAN 不需要 |
| 视野裁剪 | 倾向**不裁剪**（客户端全知） | 朋友局；裁剪要让服务器为每人算一遍视野 |
| 输入单元 | `InputFrame` 直接当协议单元 | `players.gd` 已经是 `slot → InputFrame`，引擎不认识是谁写的 |
| 内容分发 | 客户端读同一份关卡 JSON + 版本校验 | 服务器只发实体快照，不发地图 |

**已冻结、不进联机范围的机制**（2026-12-12 从内容层撤出，底层保留）：
对接/焊接与解除、电子战（无线链路 / 入侵 / 夺取）、敌方登舰、远程渗透。

- 索引见 `game.gd` 顶部《冻结机制总表》
- 入口是 `levels/dock_demo.gd` 里 9 个 `DEBUG_*`（当前全 false）
- 只要不暴露给客户端，它们就**不需要**意图化 + 服务器裁决
- 协议里给它们留 `Command` 编号扩展位，将来复活不改协议版本

`《第七码头》` 现在的形态是**纯清剿**：每台车出厂配置固定，模块会被逐块打掉，但不能重组。

---

## 1. 分层清单（从下往上加，每层独立验收）

### L0 · 决策
见上表。剩余开放项：人数（2–4 人可大幅简化 lobby/观战/分屏）、快照率、实体预算。

### L1 · 身份层（PlayerHub）—— 一切的前提

现状：`players.gd` 只有 `slot → InputFrame` 与 `core → slot` 两张表；`game.player_assembly` 是单数。

要加：
- `PlayerHub` 实体：`slot / 装配体(可空) / 输入源 / 相机焦点 / 名字 / 阵营`
- 把所有 `player_assembly` 的单数假设改成"按 hub 取"（改动面最广，但机械）
- 输入源多态：`Human`（本地）/ `AI`（NPC）/ `Network`（远端）—— **同一个接口**，
  这就是"玩家扮演 NPC"的全部机制
- 相机：每个客户端只渲染自己的 hub，因此客户端只需要一个相机，无需分屏

验收：一台机器上 2 个 hub 各控一辆车，互不干扰。**不碰网络。**

### L2 · 输入上行层
- `InputFrame` 字段表：油门 / 转向 / 横移 / 开火 / 瞄准世界点 / 模式开关位
- 每包带 `tick` 序号 + 时间戳（现在不用，将来加预测不用改协议）
- 服务器每 tick 收包 → 写进对应 hub 的 slot；丢包 = 最新覆盖
- 键位映射留在客户端（客户端自己跑 `Human` 产出 `InputFrame`），服务器永不见按键

验收：客户端能驱动服务器上的车。

### L3 · 命令上行层（A 类交互）
- `Command` 枚举：切近防塔 / 切对空 / 面板接线 / 修复 / 打残骸 / 重开
- 可靠有序 + 幂等（断线重放不能把炮塔切两次）
- 服务器校验：只能作用于自己那棵逻辑树
- 给 B 类（对接/黑客）预留编号，不实现

验收：客户端按 V，服务器上的近防塔真的开关。

### L4 · 状态下行层（快照）
- 稳定实体 id：装配体 id + 模块 id（跨帧不变；物理分裂后子体能继承/派生）
- 快照内容：装配体 transform/velocity → 每模块 hp/state → 子弹 → 爆炸区/Nature 变化
- 事件型增量（分裂/析构/命中）走可靠通道；连续量走不可靠 + 插值
- 20–30Hz 快照 + 100–150ms 插值缓冲；先全量，量测后再上脏标记
- **不用 Godot `MultiplayerSynchronizer`**：这个世界节点树是动态的（焊接/分裂/销毁），
  实体 id + 自定义快照字典更简单、更好调试

验收：两台机器看到同一场战斗，位置误差 1–2px。

### L5 · 视图层（客户端瘦身）—— 最大的一块重构
- 客户端不建刚体、不跑 AI、不跑生命周期，只消费快照
- HUD 全部从"直读引擎"改成"读视图模型"：信号面板、能源台、悬停提示、残骸提示、爆炸区
- 本地视觉预测（准星、炮塔朝向）可选，纯美术层

验收：客户端画面与 HUD 数字与服务器一致，客户端断开物理后不崩。

### L6 · 会话层
- 房主开服（listen server）、加入、slot 分配、名字、选关卡
- 出生点复用 `playerSpawn` Nature：顺势支持"出生点指定载具"
- 断线：车交给 AI 继续在场；重连 = 夺回（比车消失好得多）

验收：两人进出房间不崩、车不消失。

### L7 · 观战与接管
- 观战相机、热接管 NPC、交出控制权
- 完全建立在 L1 的"换输入源"上，几乎不需要新机制

### 横向关注点
- 时钟：服务器 tick 是唯一时间，客户端只插值
- 调试工具：网络统计面板 + 快照录制/回放（比任何功能都重要，L2 就一起做）
- 内容一致性：客户端与服务器的关卡 JSON 版本校验
- 确定性：不需要（只有服务器跑物理）

---

## 2. 落地顺序

```
M0 = L1            单机多 hub                     ← 下一步
M1 = L5(部分)      HUD 改读视图层（单机就能做）
M2 = L2 + 最小 L4  一条链路跑通（一台车）
M3 = L4 完整       快照 + 插值 + 实体 id
M4 = L3            命令层
M5 = L6            会话 / 重连
M6 = L7            观战 / 接管
```

**M1 刻意提前**：HUD 改视图层是唯一"不网络化也不得不改"的大重构，越早做越省事；
做完之后 L4/L5 只剩数据搬运。

---

## 3. 下一步（下次开工从这里接）

**M0（L1）已完成 · 2026-12-12**
- 新增 [player_hub.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/players/player_hub.gd)：`slot / 装配体(可空) / 输入源 / 相机 / 名字 / 阵营`
- `game.player_assembly` 从单数变量变成**转发到焦点 hub 的属性**，几百处旧引用零改动
- 引擎只新增会话级口子：`hubs` / `_open_hub()` / `_focus_hub()`，**不含任何测试分支**

验收工具（与引擎隔离，正式场景 `arena.tscn` 不受影响）：
- [hub_playtest.tscn](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/tools/hub_playtest.tscn)：instance `arena.tscn` + 挂一个工装节点，
  **只有从这个场景启动才会出现第二个人**；删掉 `tools/` 里的两个文件，引擎行为一字不差
- 工装自己维护：第二个 hub 的出生、第二套键位（IJKL / UO / `.` / `,`）、P 键交人、
  鼠标驾驶接线随焦点搬 —— 这些**都不在 `game.gd` 里**
- 引擎侧给工装的口子只有：`hubs` / `player_assembly` / `TEST_STAGE` / `_open_hub` / `_focus_hub` /
  `_make_player_assembly` / `nature_rects()` / `_current_model` / `_player_needs_pose` / `_stage_builtin_wireless`

验收通过：`arena.tscn` 跑出 1 个 hub；`hub_playtest.tscn` 跑出 2 个（headless 各 240/300 帧无报错）。

**多人底层单元测试（同样在 tools/，引擎零引用）**
- [netplay_unit.tscn](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/tools/tests/netplay_unit.tscn)：
  `godot --headless --path . res://tools/tests/netplay_unit.tscn`，**退出码 = 失败条数**
- 覆盖 5 类契约：槽位表（唯一发放 / 越界安全 / 核心↔槽位↔帧）、hub 身份（槽位唯一 + 核心绑自己）、
  焦点转发（读只读焦点、写只落焦点）、输入隔离（只喂一台输入，另一台 < 2px）、
  车毁后 hub 仍在（重连夺回的地基）
- 24 条断言全过。用法上注意两点：物理用例要先把被测车挪到空地（否则分不清"没输入"和"被墙顶"），
  销毁用例直接调引擎处理函数而不走 bus（走 bus 会触发音效，headless 退出时报资源占用）

**M1（L5 部分）已完成 · 2026-12-12**
- 新增 [view_state.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/view/view_state.gd)：纯数据视图模型
  （车型/击杀/速度/质心/惯量/逐模块 hp·state·output/燃料/信号端口表），**规约：里面不许出现任何引擎对象**
- 新增 [view_builder.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/view/view_builder.gd)：全局唯一"为了 HUD 摸引擎"的地方。
  联机客户端不跑它，改由下行快照填同一份 `ViewState`
- [game.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/game.gd) 的 `_update_hud` / 信号面板 / 出力控制台全部改读视图模型；
  面板的**写路径**（改接线、拖出力滑条）改成回调：`_signal_pick_options` / `_apply_signal_override` /
  `_set_output_scale` / `_set_module_output`——单机直接落引擎，联机换成发命令，面板一行不用改
- 单元测试加到 **38 条**，新增硬契约：递归扫描视图模型的每个字段，确认**不含任何 Object 引用**
  （这条是联机客户端的生死线：漏一个模块对象，客户端在"还没同步到"的那一帧就崩）
- 剩余：历史分支 HUD（阶段 9 / 16–24 的 `*_hud_text`）仍在直读引擎，但它们只在测试场景跑；
  正式内容（`TEST_STAGE = 25`）的读数已全部走视图模型
- 验收：`arena.tscn` 240 帧、`hub_playtest.tscn` 300 帧、单测 38/38 全过，HUD 文案逐字未变

下一步：M2 · L2 输入上行（一条链路只驱动一台车），协议单元 = `InputFrame`，测试套件照这个模式往上加。

**M2a（L2 输入上行）已完成 · 2026-12-12**
- 新增 [input_codec.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/input_codec.gd)：定长 20 字节
  （魔数 + 版本 + 按键位 + tick + 三个 f32），只放输入不放按键
- 新增 [input_inbox.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/input_inbox.gd)：服务器侧收件箱，
  语义 = **最新覆盖**；重复 tick 与迟到旧包一律丢；收到 / 采纳 / 丢弃三个计数留给网络统计面板
- `InputSources.Network`：第三类输入源（Human / AI / Network 同接口）。它不猜不外推，
  链路没数据就交空帧——**传输层不在引擎里**，`receive(slot, bytes)` 谁来调都行
- 坏包边界：魔数 / 版本 / 长度 / NaN 四道拒收，钳制只发生在网络边界一次，物理侧不用再怀疑输入
- 单测 **55 条全过**，新增 19 条含端到端：把字节喂进收件箱 → 服务器上那台车真的动了（28.5 px）
- 没开端口：测试用假线注入字节，链路语义与传输实现解耦

下一步：M2b · 最小 L4（一台车的下行快照，直接填 `ViewState`），然后用一条本机假线把双端跑成一场比赛。

**M2b（L4 最小下行 + 双端验收）已完成 · 2026-12-12**
- 新增 [snapshot_codec.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/snapshot_codec.gd)：世界快照
  （逐实体 id/位姿/速度 + 逐模块 hp·state），一帧 ≈ 200 字节；只传"变的东西"，形状/能力两端读同一份内容重建
- 新增 [puppet_world.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/puppet_world.gd)：`capture`（服务端）/
  `apply`（客户端，插值不外推）。实体 id = `AssemblyBody.net_id`，按创建顺序发号，两端摆场一致就指同一台车
- 新增 [net_session.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/net_session.gd)：`PacketPeerUDP` 传输
  （20Hz 快照 + 20Hz 上行心跳、3 秒超时清客户端），静态状态不占 autoload
- 入口改成 [lobby.tscn](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/lobby.tscn)：单人 / 做服务 / 做客户端
  三条分支；只有 `NetSession.mode` 不同，进的是同一个 arena
- 客户端 = **观看模式**（[game.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/game.gd) `_net_watch`）：
  刚体全部 `freeze`、控制器断输入源、`_physics_process` 只做"套快照 + 刷 HUD"；
  连接按钮在进场之后（[net_overlay.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/net_overlay.gd)），相机仍跟第一台车（房主）
- 顺手给了两个命令行开关（验收/无头服务端用）：`--host` / `--connect <ip>`
- 单测 **61 条全过**（新增 6 条：快照往返、截断拒收、套用后位姿精确复原）

人工验收（两个窗口）：
1. 运行 → 联机入口
2. 窗口 A 选「做服务（房主）」→ 顶部显示 `服务端 · 端口 27015 · 客户端 0`
3. 窗口 B 选「做客户端（观看）」→ 画面冻结，顶部有地址框与「连接」按钮 → 点连接，
   状态变 `已连接 · 快照 N · 只观看`
4. 在 A 里开车：B 里那台车跟着动；B 不能操作（本地模拟已冻结）
5. 已知边界：B 看到的是本机重建的同一关 + 服务器位姿/血量，子弹与特效不跟随

下一步：M3 · L4 完整（实体增删事件、插值缓冲与丢包下的稳定，然后才是 L3 命令层）。

**M3a（插值缓冲 + 实体销毁）已完成 · 2026-12-13**
- 新增 [snapshot_buffer.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/snapshot_buffer.gd)：快照排队后
  **延迟 120ms 显示**，两帧之间线性插值（位置/朝向/速度），**绝不外推**；丢一两个包只是插值区间变长，不会停住再瞬移
- 客户端实体销毁：[puppet_world.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/puppet_world.gd) 里
  "快照没有 = 服务端已销毁" → 本地**隐藏**（不 `node_free`，id 是创建序号，删了再接不上）；同 id 再现就重新显示
- 本机没有的实体只记账（`PuppetWorld.unknown`），日志里能看到——这是"还画不出子弹/分裂碎片"的量化指标
- 单测 **68 条全过**（新增 7 条：缓冲中点插值、120ms 延迟、不外推、销毁隐藏/再现恢复、未识别计数）
- 两个真进程复验：`快照 37 → 77 · 刚体 7 · 未识别 0`

下一步：M3b · **模块定义登记表**（`def id → ModuleDef`），让客户端能画出服务端运行时新生成的实体
（子弹、分裂碎片、增援）；之后才是 L3 命令层。

**M3b（def 登记表 + 客户端建影子体）已完成 · 2026-12-13**
- 新增 [def_registry.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/def_registry.gd)：`def id → ModuleDef`
  的唯一解析入口。内容模块走 JSON 表（`content/prefabs/module_defs.gd`），内置件（`bullet` / `bullet_air`）补在 match 里
- 快照升到 **v2**：每个模块多带 `def id` + 局部变换。客户端因此能对"本端根本不存在"的实体
  现场烘一个**影子体**（冻结、`collision_layer=0`、不进控制器）——只显示，不模拟
- `spawn_component` 不广播 `assembly_spawned`，客户端要自己登记，否则每帧都会重建一遍（已处理）
- 快照体积：42 模块 ≈ 1.8KB/帧（20Hz ≈ 36KB/s，LAN 无压力；超过 MTU 会走 IP 分片，量测后
  再决定要不要做 def 去重表）
- 单测 **72 条全过**（新增 4 条：def id 往返、局部变换往返、影子体能建出来、影子体冻结不碰撞）
- 两个真进程复验：v2 快照收发正常，`未识别 0`

下一步：L3 命令层（客户端能真的按一下 → 服务器执行），以及快照按实体预算裁剪。

**M3c（统一特效入口 + 爆炸/激光下行）已完成 · 2026-12-13**
- 新增 [fx.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/fx.gd)：**唯一**的特效数据入口，每条自带
  `scope`——`LOCAL` 只本机画（准星/悬停/瞄准预览，客户端自己算得出来，不占带宽）、
  `GLOBAL` 两端都要看（爆炸圈/激光束，客户端没有这份数据）
- 新增 [fx_layer.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/fx_layer.gd)：唯一绘制入口，
  服务端与客户端共用；两端差别只在**数据从哪来**，不在画法
- [damage_nature.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/nature/damage_nature.gd) 不再自己 `_draw`：
  爆炸圈 / 激光束改为 `Fx.blast` / `Fx.beam`（GLOBAL），key = 实例 id——
  激光每帧续命靠 key 去重，不重复建、不重复占带宽
- 快照升到 **v3**：末尾追加特效表（key/kind/位姿/半径/尺寸/颜色/ttl）。客户端按 key 覆盖续命，
  **靠 ttl 自然过期**，不需要销毁包
- 单测 **80 条全过**（新增 5 条：只有 GLOBAL 上下行、特效往返、key 去重、ttl 过期）
- 两个真进程复验：客户端 `特效收到 11（当前 1）`

下一步：

1. ~~（M1）HUD 改读视图层~~ 已完成；历史分支 HUD 等复活那些机制时再一起迁
2. ~~（M2a）输入上行~~ 已完成；~~（M2b）下行快照 + 双端观看验收~~ 已完成
3. ~~（M3a）插值缓冲 + 实体销毁~~ 已完成；~~（M3b）def 登记表 + 影子体~~ 已完成
4. ~~（M3c）统一特效入口 + 爆炸/激光下行~~ 已完成
5. ~~（M4 / L3）命令层~~ 已完成，见下
6. ~~（M5 / L6a）加入：客户端连上 = 服务端给一台车 + 下发身份~~ 已完成，见下
7. 下一步：L6b（断线重连夺回 / 车毁了 hub 留着 / 离开时回收），再接驾驶手感（预测或输入回滚）

**M4（L3 命令上行）已完成 · 2026-12-13**
- 新增 [command.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/command.gd)：命令（切近防塔 / 切对空 /
  面板接线 / 修复 / 打残骸 / 重开）+ 回执两套编解码。**命令包里没有槽位**——客户端在协议层面
  就说不出"操作别人那台车"；B 类（对接 / 黑客）只占号（101/102），服务端回 BAD_CMD
- 新增 [command_outbox.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/command_outbox.gd)：客户端
  **停等**队列（一次只在链路上放一条，150ms 重发到有回执为止）。命令来自按键，一秒几条，
  停等只多一个 RTT，换来服务器侧 seq 永远连续
- 新增 [command_inbox.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/command_inbox.gd)：服务端
  **有序 + 幂等**——`seq = 上一条 + 1` 才执行；`seq ≤ 上一条` 只补回执不再执行；跳号不回执等重发
- [net_session.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/net_session.gd) 按魔数多路复用
  （'AT' 输入 / 'AS' 快照 / 'AC' 命令 / 'AK' 回执）；新连接到达时用 `on_arrival` 问上层要槽位
- 服务端执行与归属：[game.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/game.gd) `_net_apply_command`
  按槽位查 hub，接线命令再验"目标与源都在这棵树上"；远端结果一律回执，日志逐条可见
- 客户端：V/X/Y/H/Enter 改成发命令；**信号面板 / 出力控制台 / HUD 读数一律以"我自己那台车"为准**
  （`_local_assembly()`：客户端把 hub 标成 `is_local = false`，没有车 → 面板为空），
  绝不拿"正在观看的那台车"冒充，否则接线会写到房主车上
- 状态条显示"发 / 重发 / 待确认 / 最后回执"
- 单测 **112 条全过**（新增 23 条命令层 + 9 条"本机载具边界"）
- 两个真进程复验：客户端每 2 秒发"修复"→ 服务端逐条打
  `[net] 命令 #3 修复（槽位 -1）→ 这条连接还没有自己的 hub`，客户端收到同一条回执（结果码 1）
- 已知边界：① 客户端**还没有自己的载具**——L6 的加入/选车没做，`_net_assign_slot` 一律 -1，
  所以客户端的命令全部被拒、面板全空，相机只是跟着服务器那台车观看（**已被 M5 覆盖**）；
  ② 客户端 V 与单机 V 不完全等价（阶段 25 单机 V 是浮游盾，盾不在 A 类枚举里）；
  ③ 接线状态还没有下行（快照不带 signal_overrides）；等 L6 给客户端发车之后，
  "客户端接线"才会真正出现，那时要一起补这根下行

**M5（L6a 加入）已完成 · 2026-12-13**
- 服务端 `_net_join(key)`：来一条连接就**开一台新车**（`_make_player_assembly` + `_open_hub`，
  与本地开局同一条路），出生点 `_net_free_spot()` 绕原点找不压地形、不贴其他车的空地；
  这台 hub `is_local = false`、相机 `enabled = false`——不抢房主的视角
- 身份下行：新包 `'AH'`（hello）= 槽位 + 载具 net_id，由 [command.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/command.gd)
  编解码；客户端拿到它之前"HUD 空、命令被拒"，拿到之后就知道哪台是自己的
- 输入上行接通：服务端一个 `InputInbox`（slot → 最新帧），远端 hub 的 `Network` 源直接读它；
  客户端把本机键位（`Human` / `HumanMech`）的帧 20Hz 发上去——**服务端至今没见过任何按键**
- 客户端认领：[game.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/game.gd) `_net_track_my_body()`
  按 net_id 找到影子体当"我的车"，相机 `reparent` 过去（沿用同一份平滑/缩放配置）；
  `_local_assembly()` 在客户端返回它，HUD / 面板 / 控制台从此读自己的车
- 影子体 uid 修正：[puppet_world.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/puppet_world.gd)
  把服务端快照里的模块 uid 原样搬回影子体——hp/state 回写与命令里的 uid 都靠它对齐
- 影子体 def 补齐：[def_registry.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/def_registry.gd)
  登记了概念示例关玩家车的代码件（demo_hull / demo_skirt / demo_glacis / demo_cannon）
  和近防塔（w2_ciws / w3_ciws_turret）。**症状对照**：服务端车完整、客户端"只有几个点"
  = 那几块 def 没登记，影子体退化成了通用弹体；单测里加了一条"玩家车每块 def 都必须登记"的回归断言
- 掉线回收（重连不再是"两台车"）：`NetSession` 把超时的连接连同槽位交回上层，
  [game.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/game.gd) `_net_leave(slot)` 摘 hub / 车 /
  核心绑定；重连 = 旧车没了 + 新车上出生点。**车被摧毁 ≠ 人走了**：车毁时 hub 留着
- 远端输入会过期：[input_inbox.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/input_inbox.gd)
  超过 0.5s 没新帧就返回空帧——否则掉线前最后那个"满油门"会让那台车一直开下去，
  看起来就像"旧车还在受同一个客户端控制"
- 单测 **131 条全过**（新增 14 条：hello 往返、加入开新车 / 不抢相机 / 不叠车、输入进自己槽位、
  命令落自己车、影子体 uid 对齐、玩家车 def 全部登记、掉线回收、输入过期）
- 两个真进程复验：服务端 `[net] 加入：127.0.0.1:63001 → 槽位 7 · 载具 net_id 17`，
  随后 `命令 #1 打残骸（槽位 7）→ 已执行`、`#2 修复（槽位 7）→ 已执行`；
  客户端 `认领自己的载具 net_id 17`，回执全为 `已执行`
- 已知边界：① 掉线不回收（hub 与车留在场上）；② 还没做"车毁了 hub 留着、重连夺回"；
  ③ 客户端接线面板仍是空的（快照不带 signal_overrides），但**现在有车了**，
  接线命令会带着正确的 uid 落到服务器（单机端可见生效）

**M6（客户端本地视野 / 鼠标瞄准 / 接线下行）已完成 · 2026-12-13**
- **可见性归客户端**：黑幕不是"服务端替某个客户端算"的东西。
  `_update_player_vision` 的眼睛改成 `_local_assembly()`（单机/服务端 = 焦点车，
  客户端 = hello 分给我的影子体），客户端在 `_net_watch_step` 里自己调；
  没有自己的车就不画黑幕。相机同样在客户端本地跟车
- **瞄准点随输入帧上行**（输入协议 v2，28 字节）：`InputFrame.mouse_world` 是**输入**，
  客户端算自己的鼠标世界坐标发上去，服务端写进那台车的 `mouse_world`。
  以前远端车用服务端自己的鼠标 → 车对着服务端窗口里的坐标转；现在对着玩家的鼠标转
- 远端车按本机同一套驾驶接线（`turn ← steer`），两边手感一致
- **接线随快照下行**（快照 v4）：每个实体附带 `signal_overrides`（模块 uid / 端口 /
  源 uid / 语义），影子体按 uid 写回本地，信号面板显示的就是服务端真实接线；
  客户端改接线命令里的 uid 也因此对得上
- def 登记表补了 `wl1_link`（无线模块），客户端不再把它画成通用弹体
- 单测 **137 条全过**（新增：瞄准点往返、接线覆盖写回影子体 / 面板状态、客户端黑幕跟着自己车）
- 影子体的"控制权"：认领自己的车时置 `controlled = true`。影子体默认是"别人家的刚体"，
  面板会一律显示**未接入 / 灰色且不可改**——这台代表的是本机玩家，必须恢复控制权语义
- 单测 **140 条全过**（+3：客户端自己那台车的面板行不再是 off、认领后 controlled 为真）
- 已知边界：视线遮挡用**本机同一张图**的 Nature 几何（客户端跑同一个关卡场景，坐标天然一致）。
  将来若支持"客户端不加载关卡 / 专用服务端"，再补一包静态地图下行

## 内容分发（mod / 多人）· 设计定稿 · 2026-12-13

- **分工**：服务端跑全部逻辑（动力学/AI/ability/内容推进），客户端只画——
  按服务端下发的位姿流与离散事件做**运动学**插值，不跑动力学、不跑 AI、不跑脚本
- **客户端连服不执行** mod 脚本，但**完整下载**（故意如此：mod 靠"玩过的人"传播，
  谁玩过谁的客户端就握着完整内容，之后可以自己开服）
- **发布形态**：内置内容在 pck；外部目录可选覆盖（同名**外部优先**）。
  解析顺序 `会话缓存 → <exe>/content → user://content → pck`
- **打包**：松散文件（`.json` + `.gd` 文本 + 图片）；不开 `.pck` mod。
  外部图片走 `Image.load_from_file`，不要 `load()`（导出后没有导入器）
- **脚本加载能力**：运行期 `load()` 新 `.gd` 可行（`ModuleAbility` 已有 class_name）；
  **热替换不可行**（旧实例仍跑旧代码），mod 集合一局固定，换 mod 重开
- **前提**：所有数据先落 JSON（含 demo_* 代码件），模块 schema 拆 `draw / sim / wiring`，
  id 加命名空间（`core:` / `mod_id:`）
- **清单**：关卡建立时遍历真实引用生成，条目带 `kind(draw|sim)`、`name`、`size`；
  树状一致性只负责**报错定位**，检测靠文件指纹（size/hash）
- **传输**：内容同步走**独立 TCP 通道**（可靠、可续传），UDP 只跑游戏流量
- **导出**：`include_filter` 必须含 `*.json`，否则 pck 里没有内容（现在的预设是坏的）

### 实施计划（按序，每步独立可验收；当前：第 5 步完成，下一步第 6 步）

| # | 做什么 | 验收 |
|---|---|---|
| 1 | **内容全量 JSON 化**：`demo_hull/demo_skirt/demo_glacis/demo_cannon`、`w2_ciws/w3_ciws_turret/wl1_link/s1_aim/r1_radar/r2_radar_lead`、阶段 25 的 `turn←steer` 接线与视野参数 → JSON；模块 schema 拆 `draw / sim / wiring`；id 加 `core:` 命名空间 | 现有 140 条单测 + arena 240 帧冒烟全过，单机表现逐字不变 |
| 2 | **ContentResolver**：`会话缓存 → <exe>/content → user://content → pck`；所有 loader 改走它；`--content-root`；启动打印内容根与命中文件数；修 `export_presets.cfg` 的 `include_filter="*.json"` | 改外部同名 JSON 立即生效；导出的 exe 能读到内容 |
| 3 | **清单 + 校验**：关卡建立时遍历真实引用产出清单（`name/kind(draw|sim)/size`）；树状传播只用于定位报错 | 删一个 JSON → 客户端准确报出缺哪个 + 祖先链 |
| 4 | **TCP 内容通道 + 缓存**：WELCOME(清单) → 差集 → 分块/续传 → 校验大小 → 写 `user://cache/<服务器指纹>/` + `manifest.json`；进服前进度页 | 清空缓存连服自动补齐并进入；断线能续传 |
| 5 | **用缓存开服**：读缓存 manifest 挂外部根 + "将运行 N 个脚本"同意书（默认仅数据） | A 开 mod 服 → B 连 → 关 A → B 用缓存开服 → C 连 B 仍拿到同样内容（三级传播） |
| 6 | **dev 工具**：外部加载新模块 → 造新车 → 新地图 → 新关卡，一条命令起服 | 专用于压 2~5 的链路 |

护栏（第 4/5 步一起做）：内容先写 `.part` 再改名（半截文件永远不进读根）；同名覆盖本机内容；单文件/整包上限 + 按最近使用淘汰。
（原计划的"缓存不在加载路径上 / 开服前同意书 / manifest.json"已被 2026-12-13 的改版取消——内容直接落进本机内容目录，见第 5 步记录。）
待确认：~~内容同步是否允许开第二个 TCP 端口~~ → **已按"允许"实现**：内容通道固定 `游戏端口 + 1`（27015 → 27016）。

### 第 2 步完成记录 · 2026-12-13

- 新增 [content_resolver.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/content/content_resolver.gd)：
  内容 JSON 的**唯一**读取入口。根优先级 `--content-root → 会话缓存 → <exe>/content → user://content → res://content`，
  **同名外部优先**，外部没有才回落到 pck；`read_text / exists / source_of / roots / hits / report`。
  每个文件来自哪个根只打印一行，`report()` 启动汇总一次（根列表 + 各自命中数），不刷屏。
- 5 个 loader 全部改走它（[module_defs.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/content/prefabs/module_defs.gd)、
  [vehicles.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/content/prefabs/vehicles.gd)、
  [artifact_materials.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/content/prefabs/artifact_materials.gd)、
  [nature_materials.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/content/prefabs/nature_materials.gd)、
  [level_loader.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/content/prefabs/level_loader.gd)）：
  路径常量改成相对 `content/` 的（`data/modules.json`），`FileAccess` 直读全部删掉，行为不变。
- `--content-root <path>` **必须写在 `--` 之后**（`godot ... -- --content-root C:/x`）：
  写在 `--` 之前引擎会当成未知参数直接退出，轮不到我们的代码。
- [export_presets.cfg](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/export_presets.cfg) `include_filter` 补 `*.json`。
- 验收：单测 **155 条全过**（新增 7 条：根顺序 / 会话根同名优先 / 回落 pck / 空串交给 loader 报错 / 撤根复原）；
  `arena.tscn` 240 帧、`hub_playtest.tscn` 300 帧无 ERROR，启动各打一行 `[content] 根 = … → res://content(7)`。
  外置验证两次：`--content-root` 与 `user://content` 各放一份改过 id 的 `modules.json`，
  都命中外部那份并让 loader 当场报"引用了未登记的模块"——即**改外部同名文件立即生效**。
- 未验证：本机没装导出模板，`打包 exe 能读到内容` 这条留到有模板的机器上跑一次。

### 第 3 步完成记录 · 2026-12-13

- 新增 [content_manifest.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/content/content_manifest.gd)：
  从一关出发顺着真实引用走一遍（`level → map → nature_materials`、`level → npcs → vehicles → modules →
  artifact_materials`，模块内部再解析 `base` 继承与弹药 id），产出
  `entries[{name, kind, size}]` + `missing[]` + `broken[]`（两条带**祖先链**）。
  只读 + 对 id，不构造 ModuleDef、不建节点 —— 跑清单不改变引擎状态。
- `kind` 当前 7 个文件全是 `draw`（客户端跑同一个关卡场景，缺哪份都画不出来）；
  `sim`（只有跑逻辑的一端要）留给以后的平衡/参数表，表在 `KINDS` 里一行改。
- [level_loader.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/content/prefabs/level_loader.gd)
  `load_level` 第一件事就是建清单并打印，清单同时塞进返回值（`out.manifest`）留给第 4 步做差集。
- 报错格式：`[manifest] 缺 data/modules.json ← data/vehicles.json ← data/npcs.json ← data/levels.json`
  （近的在前，读起来就是"谁引用了它"）；断 id 同格式，写成 `断引用：模块 core:xxx ← …`。
- 验收：单测 **168 条全过**（新增 13 条：7 个文件都在清单里、全 draw、size > 0、内容干净、
  未知关卡被点名且链从 `data/levels.json` 起）；`arena` 240 帧、`hub_playtest` 300 帧无 ERROR，
  启动各打一行 `[manifest] 关卡 dock_demo · 7 个文件 · 31.8 KB`。
- 真"删一个 JSON"复验：把 `content/data/modules.json` 临时改名后跑 arena，
  输出上面那行完整链（文件数从 7 降到 5：模块表没了，材质表也跟着不再被引用），
  跑完已还原、`git status` 里该文件无改动。

### 第 4 步完成记录 · 2026-12-13

- 新增 [content_protocol.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/content_protocol.gd)：
  TCP 上的长度前缀帧（`[u32 长度]["AC"][版本][类型][载荷]`）+ 五种消息
  `WELCOME / REQUEST / CHUNK / DONE / ERROR`。坏魔数/坏版本的帧直接丢，不打断通道。
- 新增 [content_cache.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/content_cache.gd)：
  `user://cache/<内容指纹>/`，分块写在指定 offset，`manifest.json` 只在整份收完后才写。
  **缓存不在加载路径上**：挂不挂、挂给谁，是会话层一句话的事。
- 新增 [content_host.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/content_host.gd)：
  房主侧 TCP 服务端，端口 = 游戏端口 + 1。按请求从 ContentResolver 读**本机真实那份**字节，
  所以外部 mod 内容也照发；客户端要哪段给哪段，天然支持续传。
  [game.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/game.gd) 只在 `HOST` 角色下挂它，跟场景生死。
- 新增 [content_client.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/content_client.gd)：
  收清单 → 差集 → 逐块请求 → 边收边写 → 每文件收完**当场验大小** → 写 manifest。
  三条省钱路径：缓存已齐的文件跳过、本机有同尺寸文件直接拷、半截文件从断点接着要。
- [lobby.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/lobby.gd)：客户端改成
  **先同步再进场**（进度条 + 一句话），成功后 `ContentResolver.set_session_root(缓存目录)`
  再 `NetSession.start_client` 进 arena；单人与做服务都会撤掉上一次的会话根。
- 顺手删掉 `NetSession.prepare_client`（"先进场后连接"的切角色入口，已被上面的流程取代）。
- 验收：单测 **187 条全过**（新增 19 条：协议往返 / 半帧 / 坏帧、服务端监听、
  内容一致时网络传输 **0 字节**、缓存逐字节等于服务器、砍半后续传只补缺的一段、续传后仍逐字节一致）；
  `arena` 240 帧、`hub_playtest` 300 帧、`lobby` 30 帧无 ERROR；
  `arena --host` 打 `[content] 内容服务端 :27016 · 7 个文件 · 指纹 1ec991f9ffe47aa2`。
- 已知边界：① 内容通道只跑本进程/本机验证过（127.0.0.1 真 socket），跨机没测；
  ② 客户端 GUI 流程（lobby 按"做客户端"→ 进度条 → 进场）没做无头自动验收，要人工点一次；
  ③ 指纹只认 size，同尺寸换内容识别不出来（第 3 步的约定，hash 留到量测后）。

### 第 5 步完成记录 · 内容落盘到 exe 同级 + 单关文件 · 2026-12-13

设计改过两次，最终形态（用户拍板：**不作区分，写 exe 同级目录**）：

- **内容落盘 = 本机内容目录**。`ContentCache.root()` 返回 **exe 同级 `content/`**
  （发行版就是游戏目录）；引擎目录不可写、或当前是编辑器/源码运行（那时 exe 是引擎本身，
  不该往引擎安装目录塞内容）时退到 `user://content`。两者本来就是 `ContentResolver` 的优先读根，
  所以：客户端同步完**不用挂会话根**，进场直接读；下一次启动、自己开服发的也都是这一份
  —— "玩过的人握着完整内容"就是靠这条。
- **不再按指纹分目录、不再写 manifest、不再有"用缓存还是用本机"的同意书**。
  同名就是同一份内容，直接覆盖；「做服务」永远用本机内容（它可能已被上一局更新过），
  [lobby.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/net/lobby.gd) 因此回到最短的那条路。
- **先写 `.part` 再改名**：内容目录是读根，半截 JSON 会被 loader 当成坏内容读走，
  所以只有整份写完、大小验过才 `rename` 成正式文件；续传接着往 `.part` 里写。
- **单关文件** `data/levels/<id>.json`：整个文件就是一关（不套 `levels` 数组）。
  [level_loader.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/content/prefabs/level_loader.gd)
  `level_def()` 先看它、没有才回 `level.json` 的表里查；
  [content_manifest.gd](file:///c:/Users/Scrooge/Documents/GitHub/TheArtifact/content/content_manifest.gd)
  同一条规矩，并把它**算进清单**（没有任何"引用"指向这个文件，漏了客户端就不知道自己缺它）。
  "加一关"因此只是多一个文件，地图 / NPC / 载具 / 模块全部复用。
- 客户端日志**逐文件**写明去向，而且**落文件**（发行版没有控制台，`print` 看不到）：
  exe 同级 `log/content.log`（源码运行是 `user://log/content.log`），每次同步重写一份。
  - `已在本机 X（N 字节，来自 <根>）`：本机任何读根里已经有同尺寸的一份 —— **不下载、也不复制**，
    内容目录只装"本机原来没有的那几份"；
  - `下载 X（要 N 字节；本机读到 …）`：本机确实没有这个尺寸的副本，后面那半句写清本机读到了什么；
  - `续传`：从 `.part` 半截处接着要；
  - `收到 X（N 字节）`：真正走网络的那几份。
  最后一行汇总"网络收 N 字节 · 本机已有 M 字节"并再打一遍内容目录与日志的绝对路径。
- lobby 加命令行直连 `-- --connect <ip>`（走真流程：同步内容 → 进 arena），供无头验收。
- **关卡入口可以随便挑，文件名保留**：开服界面多一行「关卡文件」（可浏览选），或者命令行
  `-- --level <任意文件夹/xxx.json>`；留空 = 内置 `dock_demo`。
  - 选中的文件**自己就是这一关**（整个文件 = 一关）。对外**原名不变**：
    `D:/mods/dock_siege.json` → `data/levels/dock_siege.json`（`ContentResolver.level_name()`）。
    一关一个文件名 —— 来过十个关卡就是十个文件，不会像固定名那样互相覆盖。
  - 它引用的子 json **先找它所在目录**（关卡目录是最优先的内容根），再找 exe 根 / pck：
    "关卡自带一套 npcs.json 就用自带的"，没带就用工程的。
  - 客户端同步完在清单里找 `data/levels/*.json` 那一条（`ContentManifest.level_entry`）：
    有就加载它，没有就回内置关卡。服务端这一局带的就是它，两边永远是同一关。
  - 示例关卡：`mods/dock_siege.json`（第七码头 · 增援，8 个 NPC）。
    跑法：`godot --path . res://game/scenes/arena.tscn --host -- --level mods/dock_siege.json`。
  - 实测：A `[manifest] 关卡 dock_siege · 8 个文件`、内容服务端指纹 `3e70647a9d9d033a`；
    B 收 639 字节（就是那个关卡文件）+ 本机已有 32602 字节，B 的 arena 同样是
    `关卡 dock_siege · 8 个文件`，落盘 `…/content/data/levels/dock_siege.json`（639 字节）。

验收：

- 单测 **214 条全过**。内容层用例重写为"落点 = 本机内容目录 / 半截只以 `.part` 存在 /
  收完才改名 / 续传只补缺的一段 / 本机已有就不下载也不复制"；新增"落盘即可读"：服务器独有的
  关卡文件补进本机内容目录后（`ContentHost` 起服时把内容读进内存，用例才能模拟"两个进程"），
  从内容目录直接读到、`level_def()` 直接用落盘那份；新增"关卡文件"契约：
  选中的文件优先、子 json 先找关卡目录、**原名**发出去并标 `kind=level`、撤掉即回内置。
- 双进程（本机，A 只有它手里有 `data/levels/dock_demo.json`）：
  A `内容服务端 :27016 · 8 个文件 · 指纹 db942f039a5dbd83`；
  B `内容同步完成 · 8 个文件 · 收 1772 字节 · 本机已有 32602 字节`（1772 = 那个关卡文件），
  B 的 arena `关卡 dock_demo · 8 个文件`，且这份 1772 字节的 json 真实落进 B 的内容目录。
- arena 240 / hub_playtest 300 / lobby 30 帧无 ERROR；单机仍是 7 个文件 31.8 KB。

已知边界：① 本机没装导出模板，上面那次双进程是**源码运行**（落盘到 `user://content`）；
"exe 同级"这条路要拿导出的 exe 跑一次才算数（代码里就是 `OS.get_executable_path()` 的兄弟目录）。
② 跨机没测。③ `level_ids()` 仍只列 `level.json` 表里的关卡，纯外部关卡的"选关"留给第 6 步。


### 第 5 步补记 · 双进程验收怎么跑 · 2026-12-13

同进程里客户端与房主共用一个 `ContentResolver`，客户端会走"本机有同尺寸文件直接拷"的快路径，
所以单测证明不了"新文件真的到了 B 手里"。要用两个进程、而且拿一个**只有 A 才有**的文件来测
（就是上面那条单关文件 `data/levels/dock_demo.json`）：

```
# A：只有它手里有 data/levels/dock_demo.json（--content-root 指向那个目录）
godot --headless --path . res://game/scenes/arena.tscn --host -- --content-root <只有A有的目录>
# B：正常客户端流程
godot --headless --path . res://engine/net/lobby/lobby.tscn -- --connect 127.0.0.1
```

B 打完同步后，那份 json 会出现在 B 的内容目录里（`<exe>/content/data/levels/dock_demo.json`；
源码运行时是 `user://content/...`）。

## 4. 开工前需要用户拍板的
- 目标人数与是否分屏
- 视野是否裁剪（影响 L4 与反作弊口径）
- 玩家扮演 NPC 是"开局选车"还是"随时热接管"（决定 L1 是否要支持移交）

---

## 第 1 步完成记录 · 内容全量 JSON 化 · 2026-12-13

- **schema 拆三段**：`modules.json` 每条按 `draw`（形状/涂装/炮管，客户端只靠这段就能画）/
  `sim`（质量/抓地/底盘/推进器/能力）/ `wiring`（信号口）写；加载时摊平成一层，
  运行期只有一条读取路径。新增 `base` 继承（只写差异），`ability` 覆盖支持按 `type` 选目标。
- **命名空间**：内置内容一律 `core:` 前缀。查找入口 `ModuleDefs.qualify()` 自动补前缀，
  所以调用点写不写前缀都能查到同一条；跨端传的 id（快照 def id）一律带前缀。
- **代码件搬完**：`demo_hull / demo_skirt / demo_glacis / demo_cannon / w2_ciws /
  w3_ciws_turret / wl1_link / s1_aim / r1_radar / r2_radar_lead`，外加它们依赖的弹种
  （bullet / bullet_air / shell_semiauto(+air) / ciws_bullet(+air) / shell_grenade_flat）。
  `demo_defs.gd` 里只剩"按 id 取的短名入口"，不再有第二份数值。
- **阶段 25 出厂清单**搬进 `vehicles.json` 的 `player_demo`：装哪几块、焊在哪、
  出厂接线（`turn ← 自己的 steer` = 鼠标驾驶）、视野半径 1500 全是数据；
  `_make_player_assembly` 只照着摆，接线用**角色名**（hull）寻址而不是下标。
- **def_registry** 改成 JSON 优先；只有 4 个还没搬的代码弹种
  （shell_pellet / shell_bouncer / emp_round / test_slug）留在 match 兜底，搬一条删一行。
- 验收：单测 **148 条全过**（新增 4 条：清单五块 / 顺序与 JSON 一致 / 出厂接线在 /
  视野半径来自模板）；`arena.tscn` 240 帧、`hub_playtest.tscn` 300 帧无 ERROR。
