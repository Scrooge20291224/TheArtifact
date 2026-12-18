# TheArtifact · 出击编队改「队长 / 僚机」（2026-12-18）

## 用户口径

「我舰队里的载具，没有无线模块，只有核心，为啥能多个一起出击？之前的规则是，核心=玩家亲自驾驶，
只能有一个（主控机唯一），存在无线模块才能作为无人机（僚机）出击，你要不把所有出击的分成队长和僚机得了」

## 旧规则的错在哪

- `player_fleet.deploy_state()` 给**每一台带活核的车**都判 `solo = 能单独出击`；
  `deploy_plan()` 只要求编队里**至少一台** solo。
- 于是 3 台带核车可以一起出击，但玩家只有**一套输入 + 一台相机**（`arena.hubs[0]`），
  其余带核车在场上就是**没人开的僵尸车**——规则与物理实现不一致。
- 另一头：无线模块（`core:wl1_link`，`bank_size > 0`）本来是"遥控链路"，旧规则只把它当作
  "无核车的随队资格"，没把它当成僚机的**必要条件**。

## 新规则（物理底层推出来的）

| 角色 | 谁来开 | 必要条件 | 数量 |
|---|---|---|---|
| **队长** | 玩家亲自驾驶 | 有**活核**（控制根） | **全局唯一** |
| **僚机** | 无人，无线链路遥控 | 有**活无线模块**（`wireless > 0`） | 0..N |
| 货物 | 不用自己开 | 被运输载具搭载（`carrier` 非空） | 0..N |

- 带核但**没无线**的车 → 只能当队长；一趟只能带一台，第二台**不许出击**（旧 bug 就是这里）。
- 带无线但**没核**的车 → 只能当僚机。
- 两样都有 → 队长/僚机都行。
- 两样都没有 → 不能出击（能进账本、能分裂、能被运载；补核或补无线模块后自动可用）。
- 被搭载的货**不占队长位**，也不需要自己有核/无线。
- 登场仍**不预连接**：进关后玩家自己把无线链路配对（§16 U），预连接等于白送一条链路。

## 代码落地

- `engine/strategy/player_fleet.gd`
  - `deploy_state(v)` 返回 `{leader, escort, carried, ok, reason}`（旧 `solo/paired` 字段删除）。
  - `deploy_plan(leader, escorts)` 返回 `{ok, reason, leader, escorts, blocked, missing, ids}`，
    `ids = [leader] + escorts`（顺序即进场顺序，`deploy_ids[0]` 仍是玩家主控车）。
  - 新增 `default_leader()`：舰队里第一台带活核的车（界面初始队长）。
- `game/scenes/deploy_select.gd`
  - 左栏每行 = 一个勾选框（僚机）+ 一颗 ☆（只有带活核的车才有，点它换队长，单选）。
  - 没有无线的车勾选框直接禁用（写明"只能当队长"）；"只能当队长"的第二台默认不勾。
  - 右栏实时显示「队长 X（玩家驾驶）/ 僚机 N 台」与带不了的原因。
- `game/scenes/fleet_config.gd`：列表标签与汇总改成「能当队长 / 能当僚机 / 不能出击」。
- `engine/strategy/campaign_plan.gd`：`deploy_ids` 注释同步（第一台 = 队长）。

## 回归（全绿）

- `deploy_select_unit` 47 项（新增：没无线的车不能当僚机、点 ☆ 换队长、默认队长 = 第一台带核的）
- `assembly_bay_unit` 102 项（`_t_deploy_rules` 全部改写为新规则）
- `fleet_config_unit` 43 项 · `fleet_assembly_unit` 129 项 · `player_fleet_unit` 42 项
- `deploy_place_unit` 43 项 · `netplay_unit` 378 项

## 同批未同步的另三项（富尔顿，2026-12-18 已完成并测试）

1. `Fulton.tick()` 没在闲置时转交 `super.tick()` → 装置打不出弹；已修（`fulton_ability_unit` 37 项）。
2. arena 气球回收视觉：目标身上鼓气球 + 倒计时环 + 剩余秒数 + 结算残影，**不画装置到目标的连线**。
3. `bus.fulton_resolved` → `Fleet.fulton` → `PlayerFleet.import_ship` 立即入账（`captured` 标记防重刷）
   + `assemblies.erase` + `queue_free`（当场消失并加入舰队，即使这局输了也已捕获）。
