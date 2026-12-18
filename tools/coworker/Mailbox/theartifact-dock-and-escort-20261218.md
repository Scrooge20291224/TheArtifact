# TheArtifact · 修：确认对接按钮不可用 + 僚机规则收紧（2026-12-18 第二次修订）

## 用户口径

「bug1：确认对接的按钮在对接设置完成后不可用
bug2：带核心的友军，理论上是无法无限配对的，无人僚机出击除了检查无线模块，如果还有核心存在是不行的
（只要有核心，只能作为主控机），另外，无人僚机的出击，在主控机没有无线模块的情况下不可用」

## bug1 · 「确认对接」在预演就绪后被禁用（装配间）

- 根因：`game/scenes/fleet_config.gd` → `_refresh_assembly_ui()` 里
  `_dock_confirm.disabled = not _dock.rows.is_empty()`，**判断写反**。
  流程「选车 → 选对方车 → 选对方端口 → 选本车空闲端口 → 预演」把 `_dock.rows` 填满之后，
  `_refresh_assembly_ui()` 反而把按钮禁掉（`_preview_dock()` 里先 `disabled = false` 又被它覆盖）。
  于是对接永远提交不了。
- 修法：`_dock_confirm.disabled = _dock.rows.is_empty()`（有预演才让按；取消/空预演时灰着）。
- 回归：`tools/tests/fleet_assembly_unit` 新增 ⑦ 三条断言（空 → 灰、预演就绪 → 可点、取消 → 又灰）。

## bug2 · 僚机规则再收紧（两条）

| 规则 | 内容 | 实现 |
|---|---|---|
| 带核不能当僚机 | 有活核 = 自己就是一台控制根，**不能被遥控配对**（一个核心只能有一个操控者），只能当队长 | `deploy_state()`：`escort = (cores == 0) and wireless` |
| 队长没无线就带不了僚机 | 遥控链路挂在队长身上；队长没有活无线模块时，**一台僚机都带不了** | `deploy_plan()`：`has_wireless(leader)` 为假 → 整队拒绝并给出专门原因 |

附带：
- 新增 `player_fleet.has_wireless(v)`（老快照缺列 → 当作有，不拦）。
- `default_leader()` 改成**优先选"带核 + 带无线"的队长**，否则默认队长一选出来僚机就带不出去。
- `deploy_select` 界面：队长没链路时，僚机勾选框全部禁用、默认不勾，右栏单打一行
  「⚠ 队长没有无线模块：带不了僚机（去装配间给队长补一块）」。
- 装配间 `fleet_config` 的角色标签改为直接引用 `deploy_state().reason`，避免"有核+有无线"被误写成"没无线模块"。

## 现在的完整规则（DESIGN §26.12）

- **队长**（唯一，玩家亲自驾驶）= 有活核；核多台也只能带一台出门。
- **僚机**（0..N，无人）= **无核** + 有活无线模块；且**队长身上必须有无线模块**。
- **货**（被运输载具搭载）= 不占队长位、不需要自己有核/无线。
- 都没有 → 不能出击。进关后仍**不预连接**，玩家自己配对（§16 U）。

## 回归（全绿）

- `deploy_select_unit` 52 项（新增：带核当不了僚机、队长没无线时僚机自动掉队并提示、换回带链路队长后回来）
- `assembly_bay_unit` 106 项（新增：带核+带无线的车仍当不了僚机、队长没链路整队被拒、默认队长优先带无线）
- `fleet_assembly_unit` 132 项（新增确认对接按钮三态）
- `fleet_config_unit` 43 项 · `player_fleet_unit` 42 项 · `deploy_place_unit` 43 项 · `netplay_unit` 378 项
