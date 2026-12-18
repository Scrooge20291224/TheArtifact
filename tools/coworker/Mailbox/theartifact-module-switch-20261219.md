# TheArtifact · 模块开关的结构闸：根必须是活核（2026-12-19）

## 用户口径

「那个开关在逻辑链路的根 Parent=null 时候保持关闭，只有对接后检查，如果逻辑链路的根
Parent = 根模块自身时才全部开启。」

追问确认：
- 语义 = **游离件默认关，成车后自动全开**（不是纯手动状态）；
- 「根 Parent = 根本身」只有一种可能 = **核心模块**（数据结构是仿照并查集设计的，
  意思就是"这个东西是有人在控制和操作的"）。

## 现状（改之前）

§25.18 的模块开关只是**玩家显式状态**：`AssemblyBody.halted_modules`（uid → true），
`_port_value` 最先看它；界面是信号面板每行的 ⏻ 与驻车键 `M`。
没有任何"按逻辑链路根自动开/关"的逻辑。

## 新规则（已落地）

开关 = **玩家显式状态** ∧ **结构闸**：

> 逻辑链路的根必须是**活核**。根用并查集口径（`_tree_root`：沿 `connected_by` 上溯到顶，
> **不看导电**），根是核 = 有人在控制和操作，整台才算"成车"，模块全部自动开启。

- 游离件（散件 / 刚拆下来的件 / 没配对的无核无人机 / 核被打残的残骸）根不是核 → 一律关闭，
  所有输入口读 0；
- 对接成车后根变成核 → **自动全部开启**，不存"已开启"状态、不需要谁去清；
- 玩家显式关掉的仍保持关闭（开关是玩家的动作，引擎不替玩家清）——即"对接不会把玩家
  亲手关掉的模块偷偷唤醒"；
- 无线僚机的根跨刚体落在遥控端核心上：配对即"成车"，断链即"游离"，与 `controlled` 同一语义。

## 代码改动

- `engine/sim/body/assembly.gd`
  - 新增 `module_enabled(m)`：`halted_modules` 命中 → 关；否则 `_tree_root(m)` 必须是活核；
  - `_port_value()` 第一道闸从 `halted_modules.has(uid)` 改成 `not module_enabled(m)`。
  - 复用了既有的 `_tree_root()`（`_same_tree` 用的那个并查集根），没有新增第二套上溯。
- `engine/view/model/view_builder.gd`：信号面板的 `signal_inputs[*].enabled` 改读
  `module_enabled(m)`，游离件显示为关（⨂），成车后自动变开（⏻）。

## 测试

新增 `tools/tests/module_switch_unit.gd` + `.tscn`（14 项，0 失败）：
1. 散件默认关，且原始油门 1.0 时 `module_axes` 仍读 0；
2. 核（根=自己）开着，接在核上的模块开着，输入真的通；
3. 玩家显式关掉 → 结构开着也读 0；清掉恢复；
4. 无核无人机：未配对关 → 配对后根跨到遥控端核心自动全开 → 断链重新关闭；
5. 核打成残骸：根不是活核，整台关闭（核自己也不算开）。

回归全绿，与基线一致：netplay 378、evolution_drone 58、iff 29、fleet_assembly 132、
player_fleet 42（另有 fleet_config 58、deploy_select 52、assembly_bay 106、deploy_place 43、
fulton_ability 37、learning_ai 42、evolution 38、strategy 54 本轮前已跑过）。

## 文档

`docs/DESIGN.md` §25.18 新增「结构闸（2026-12-19 用户定，派生不存状态）」条目，
写明判据、四个边界与实现位置。
