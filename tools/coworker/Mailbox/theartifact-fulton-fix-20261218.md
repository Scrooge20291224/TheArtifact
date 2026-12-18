# TheArtifact · 修：富尔顿装置打不出弹（2026-12-18）

## 用户口径

「富尔顿装置啥也没射出来」

## 根因（代码层）

`engine/sim/body/abilities.gd` 里 `class Fulton extends Weapon` **整个重写了 `tick()`**，
但只写了"窗口里怎么算账"（采样、绳长脱钩、结算），**没有把发射转交给父类 `Weapon.tick()`**。
于是：
- 冷却 `fire_cd` 从不递减；
- `_shoot()` 从不被调用 → 场上一发弹都没有；
- 只有"手动喂 `on_hit`"那条路能起窗口，所以单测 `fulton_unit`（纯函数）和
  `fulton_ability_unit`（手动喂命中）全绿，实战却完全哑火。

## 修法

`Fulton.tick()` 开头加一条分支：**没在吊东西时（`fulton_target == null`）直接 `super.tick(...)`**。
有窗口在跑时仍只做采样，避免同一个装置同时吊两台（`on_hit` 也拒收）。

## 回归

`fulton_ability_unit` 新增 `_t_fires()`（33 → **37 项**，0 失败）：
用内容表造 `core:fulton`，拿真能力跑一次 `tick`，断言父类第一步产生的 `fire_cd` 状态
**被建出来**——漏掉转交时它还是 `null`，这条会当场红。
`fulton_unit` 53 项仍全绿。

## 关键文件

- `engine/sim/body/abilities.gd`（`Fulton.tick` 转交父类）
- `tools/tests/fulton_ability_unit.gd`（`_t_fires`）
