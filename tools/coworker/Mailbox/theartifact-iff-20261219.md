# TheArtifact · 敌我识别（IFF）：只有核心带阵营（2026-12-19）

## 用户口径（原话）

「给所有核心模块增加IFF（敌我识别）信息，只有核心模块才有IFF，其它是没有的。NPC会不会攻击
装配体，是看这个装配体是否包含有模块满足条件：这个模块所属逻辑链路的根模块 Parent = 根模块自身，
且那个根模块的 IFF 信息是敌对。」

更早一版曾误说"给所有模块加 IFF"，已由用户本人更正为**只给核心**。

敌对关系：三种 `PLAYER / HOSTILE / NEUTRAL`。Player 与 Hostile 互相敌对；两者都不打 Neutral，
Neutral 也不打任何一方。

## 落地规则

- **IFF 只长在核心上**：`ArtifactModule.iff()` 返回"活核 ? faction : NEUTRAL"。
  非核心模块的 `faction` 降级为**出处标签**（弹体归属 / 制造方），不参与敌我判定。
- **根 = `connected_by` 为空的模块**（本仓库核心不自引用，自引用会让 RefCounted 泄漏）。
  "Parent = 根模块自身"落地为"沿 connected_by 上溯到顶"，上溯逐边校验导电（与 `owner_root` 同路），
  于是无线僚机的根跨刚体落到遥控端核心上——它自动继承遥控者的 IFF，不需要队伍字段。
- **判据**：`AssemblyBody.is_hostile_to(mine)` = 本体内任一模块，其链路根是活核且与 `mine` 敌对。
  无核装配体 = 没有 IFF = 中立 = 谁都恨不起来；核打成残骸 / 禁用 → 立即归中立。
- **关系表只有一处**：`Types.hostile(a, b)` = Player ↔ Hostile；Neutral 全免。

## 代码改动

- `engine/core/types.gd`：新增 `Types.hostile(a, b)`。
- `engine/sim/body/artifact_module.gd`：`faction` 改为出处标签；新增 `iff()`。
- `engine/sim/body/assembly.gd`：新增 `chain_root / iff_of / own_iff / is_hostile_to`。
- `engine/sim/body/abilities.gd`：
  - `Radar.scan_for(body, module, ...)` 改为按 IFF 判敌（原签名收 faction、按"阵营不等即敌"）；
    `Radar.tick` / `TurretAI` 的 use_radar 分支同步改调用；
  - `Weapon.tick` 弹体归属改为 `AssemblyBody.iff_of(module)`（无核无人机开火也跟着遥控端）；
  - `TurretAI._find_incoming` 的"我方"改 `body.own_iff()`（近防塔别再打自己的弹）。
- `game/ai/vision_ai.gd`：追击 AI 不再固定追 `player_assembly`，每帧从
  `AssemblyBody._all_bodies` 里选**最近的敌对**装配体（`is_hostile_to` + 视线）。
- 手动点选（`Radar.on_click`）不做 IFF 过滤：那是玩家自己伸手开的一枪，不是 AI 判定。

## 测试

新增 `tools/tests/iff_unit.gd` + `.tscn`（29 项，0 失败）：
1. `Types.hostile` 真值表（中立全免）；
2. 模块级：活核 IFF = 阵营；非核心无 IFF；核打残归中立；
3. 装配体级：非核心跟根核算；中立核谁都不打；自己人不打自己人；
4. 无核无人机：未配对谁都恨不起来 → 配上敌对遥控端整台变敌对 → 断链复原中立；
5. 哨戒雷达：只锁敌对（更近的中立核不锁），中立炮台谁也锁不到；
6. 追击 AI：锁定最近敌对装配体，目标改成中立后立刻失去目标。

回归（全绿，与基线一致）：fleet_config 58、fleet_assembly 132、deploy_select 52、
assembly_bay 106、player_fleet 42、deploy_place 43、netplay 378。

## 文档

`docs/DESIGN.md` §15「归属与阵营」：把 2026-12-02 的"每个活跃核就是一个阵营、根不同即敌"
改写为本次的 IFF 规则（含"取代上一版"说明与已知边界：伤害/计分仍只看 `ignore_core`，不看 IFF）。
