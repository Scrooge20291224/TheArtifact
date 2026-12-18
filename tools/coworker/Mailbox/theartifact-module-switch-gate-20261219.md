# TheArtifact · 模块开关结构闸（补充）：闸也管能力链 + 两个例外（2026-12-19）

## 用户补充的目的

「这个机制的目的是保证任意游离体，包括装了车尾近防塔的，不会在未配对的情况下工作。」

→ 结构闸不能只闸输入口。近防塔 / 雷达 / 伺服这些**不读输入、靠自己 tick** 的部件，
必须一起停，否则游离体上的近防塔照样自己扫、自己打。

## 补充落地

1. **能力链也过闸**：`AssemblyBody.structural_live(m)`（链路根是活核，并查集口径 `_tree_root`，
   不看导电）除了给 `module_enabled`（输入口 / 面板 ⏻）用，`step_physics` 的能力分发处也用它：
   ```gdscript
   for e in abilities:
       if not e["module"].is_active(): continue
       if not is_ballistic and not structural_live(e["module"]): continue
       e["ability"].tick(self, e["module"], delta)
   ```
2. **弹体例外**（`is_ballistic`）：抛射体本来就没有核，导弹制导 / 落点逻辑必须继续跑；
   它不是"被人丢在地上的游离件"。
3. **被装件（Contain）跟着宿主算**：炮塔这类被墙 / 炮基座代理的能力件不在 `modules` 里
   （不参与动力学、不进质量），父指针由 `HullArtifact._sync_contain` 写成宿主模块
   （`contain.connected_by = 宿主`）。结构闸问它时沿宿主上溯到核——
   母舰炮塔才不会因为"没有父 = 游离件"被停掉。

## 测试

- `tools/tests/module_switch_unit.gd` 增到 **16 项**：散件上的炮 `step_physics` 后
  `fire_cd` 状态都没建出来（= 能力没 tick）；接上核即成车、正常 tick。
- `tools/tests/mothership_unit.gd` 的墙 / 炮基座用例补了一颗核（真实母舰有舰桥核心）；
  计数断言从"1 块"改为"墙 + 核两块"。23 项 0 失败。
- 回归：netplay 378、strike 59（导弹路径）、iff 29、fulton 37、evolution_drone 58、
  fleet_assembly 132、player_fleet 42，全 0 失败。

## 文档

`docs/DESIGN.md` §25.18 的结构闸条目已补：闸也管能力分发、弹体例外、Contain 父指针。
