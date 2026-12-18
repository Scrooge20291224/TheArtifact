# TheArtifact · 装配间：拆到一块不剩 = 整台车退役（2026-12-18）

## 用户口径

「只剩下1个模块的时候，再次拖拽这个模块（类似其它模块的拖拽松开），该模块回收（如果是核心类模块
就直接销毁），并把该载具从舰队移除」

## 旧行为

`fleet_config.gd` 的 `_grab_at_point()` 与 `_detach_at()` 都有硬拦：

```gdscript
if _plan.items.size() <= 1:
    _say("最后一块不能拆——拆完就不是一台车了")
    return
```

于是车上只剩一块时，那块既拖不走也右键拆不下来，必须留着这台空壳载具。

## 新规则

- 只剩**一块**时照常抓起来（`_held["last"] = true` 打标），松手/右键拆下都走同一个出口
  `_recycle_vehicle_with(def)`：
  1. **核心件直接销毁**——核心是"这台车是谁"的根，核不流通（回收一堆核 = 白送驾驶权），不进库存；
  2. **非核心件回收进库存**（`add_module_stock`）；
  3. `PlayerFleet.remove(id)` 把载具从舰队移除（顺带把搭载它的货卸下，`carrier` 清空）；
  4. 界面 `_select("")` 回到"没选车"。
- 判据只有一条"模块数 = 0"，**不设"最后一块不能拆"的特例**。
- 提示文案：`_enter_install` 的说明行加一句「拆到一块不剩 = 整台车退役（非核心件回收、核心销毁，载具移出舰队）」。

## 代码改动

- `game/scenes/fleet_config.gd`
  - `_grab_at_point()`：去掉 `<= 1` 拦截，改打 `last` 标。
  - `_drop_held()`：`last` 为真且没吸上端口 → `_recycle_vehicle_with(_held.def)`。
  - `_detach_at()`：拆完为空 → 同一个出口。
  - 新增 `_recycle_vehicle_with(def)`（销毁/回收 + 移除 + 刷新界面）。

## 回归

`tools/tests/fleet_config_unit` 43 → **53 项**，0 失败。新增 ④ `_t_scrap_last`：
- 只有核心的车：拖出去松手 → 载具从舰队移除、核心库存不变（销毁）、界面 `_id` 清空；
- 只有非核心件的车：右键拆下 → 载具移除、该件库存 +1（回收）。
其余套件不变：fleet_assembly 132、deploy_select 52、assembly_bay 106、player_fleet 42、
deploy_place 43、netplay 378 全绿。
