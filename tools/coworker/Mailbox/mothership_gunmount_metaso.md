# Metaso 同步详情 · 母舰 W0 船壳落地（覆盖更新）

- 执行时间：2026-12-15
- 操作：update（= 删旧 + 传新，API 无原地更新）；**覆盖**，非新建重复文档
- 专题：`2109958204902342656`「研究生生活」；dirRoot：`2109958205099474945`
- 源原文：`c:\Users\Scrooge\Documents\GitHub\TheArtifact\DESIGN.md` §25.11 ⑥⑦

## file_id 链路

| 阶段 | file_id | fileName | 说明 |
| --- | --- | --- | --- |
| 原文档（query 确认为现役） | `2132526900597657600` | 母舰 W0 船壳落地（2026-12-15）.md | 3 页，单测记 19 条，无 ⑦ |
| 中转（文件名用了临时名，弃用） | `2132531007460380672` | metaso_mothership_w0_2026-12-15.md | 上传成功但标题不符，随即再 update 覆盖 |
| **现役文档** | **`2132531133715353600`** | **母舰 W0 船壳落地（2026-12-15）.md** | 4 页，含 ⑥ + ⑦ + 最新验收数字 |

现役检索入口：`/api/file/2132531133715353600/preview`

## query 前置确认（update 前）

命中 `2132526900597657600`，标题「母舰 W0 船壳落地（2026-12-15）」，3 页；内容要点为 ⑥ 的类/伤害/Contain/验收（当时单测 19 条），确属现役且需覆盖。

## 新正文构成

1. **⑥ W0 实现落地（2026-12-15）** — 原文照搬（HullArtifact 单类、DMG_KINETIC/DMG_AREA、Contain 代理、mothership.json 布局与参数、cost_of 占位、原验收）。
2. **⑦ 炮基座与"正向"（2026-12-15）** — 原文照搬（`HullGunMount extends HullArtifact`、mount_forward = 外法线、Contain 位姿对齐、TurretAI 用炮座世界旋转、`_draw_barrel`、一门炮一份定义、验收 23/9）。
3. **最新验收数字（2026-12-15 收口）** — 表格：
   - 母舰单测 `tools/tests/mothership_unit.tscn` **23/23**（新增炮基座正向 4 条）
   - 母舰冒烟 `tools/smoke/mothership_shell.tscn` **9/9**（新增 4 门炮 3 条）
   - 既有单测回归 **401/401**
   - 五场景冒烟 arena / garage / forge / lobby / hub_playtest **0 ERROR**
   - 新增关键文件：`artifact/hull_gun_mount.gd`（`HullGunMount`）

## 回读检索确认（progress=100 之后）

- 查询：`母舰炮基座 HullGunMount 的正向怎么定？W0 最新单测和冒烟各多少条？`
- 结果：**命中**，`hit_refs = true`，全部引用指向 `2132531133715353600`（page 1/3/4，total_page 4）。
- 答案要点核对：`mount_forward` = 装配体局部外法线、来自 `mothership.json` 的 `guns`；`Contain` 位姿 = `Transform2D(基座正向.angle(), 宿主原点)`；单测 23/23、冒烟 9/9（+3 新增）、既有回归 401/401、五场景 0 ERROR —— 与正文一致。
- 结论：新文档已建 RAG 索引，可检索。

## 失败原文

无失败。三次工具调用均 exit 0，返回 JSON：

```
{"ok": true, "file_id": "2132531007460380672", "fileName": "metaso_mothership_w0_2026-12-15.md", "progress": 100, "progress_100": true, "note": null}
{"ok": true, "file_id": "2132531133715353600", "fileName": "母舰 W0 船壳落地（2026-12-15）.md", "progress": 100, "progress_100": true, "note": null}
```

## 备注

- 首次 update 用了临时文件名，标题与旧文档不一致，故再做一次 update 换成中文标题文件名；两次 update 都会删掉上一版，因此专题内**只有一份**该文档，无同名重复。
- SOP §1.1「当前活跃 file_id 速查」表中无此文档行（grep 全表未命中 `2132526900597657600`），故未回填；后续更新请以本文件的上表为准。
- 载荷副本：`C:\Users\Scrooge\AppData\Local\Temp\母舰 W0 船壳落地（2026-12-15）.md`（临时目录，非仓库文件）。
