# Metaso 上传详情：TheArtifact 富尔顿修复笔记（2026-12-18）

## 操作

- 动作：upload（新文件，非 update）
- 执行时间：2026-12-18 16:20 前后（完成记录 16:28）
- topic_id：`2109958204902342656`（研究生生活，唯一在用专题）
- dirRootId：`2109958205099474945`
- 工具：`C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\MetaSo\metaso_tool.py`
- Python：`C:\Users\Scrooge\AppData\Local\Programs\Python\Python310\python.exe`（3.10.11，metaso_sdk 可用）
- key：环境变量 `METASO_API_KEY` 已设置（无回落注册表）

## 文件

- 本地路径：`C:\Users\Scrooge\Documents\GitHub\TheArtifact\tools\coworker\Mailbox\theartifact-fulton-fix-20261218.md`
- 字节数：1340
- MD5：`28C3E67D338346F35D6C2425FC87ECBA`（上传前实测；逐字节原样上传，未改写）
- Metaso 侧 fileName：`theartifact-fulton-fix-20261218.md`（标题取正文首个 H1「TheArtifact · 修：富尔顿装置打不出弹（2026-12-18）」）
- 解析后页数：2（total_page=2）

## 结果

- **file_id：`2133841590959075328`**
- **progress：100（progress_100=true）**
- 未出现 errCode（无 500 同名冲突、无 4002 积分耗尽）

上传命令返回 JSON 原文：

```json
{"ok": true, "file_id": "2133841590959075328", "fileName": "theartifact-fulton-fix-20261218.md", "progress": 100, "progress_100": true, "note": null}
```

## 验证检索

- 命令：`python metaso_tool.py query --topic 2109958204902342656 --question "富尔顿 射不出来 Fulton tick"`
- 结果：`hit_refs=true`，退出码 0 → HIT
- balance：952
- sessionId：2133841711678091264

命中引用（title / page / total_page / file）：

| # | title | page | file_id |
|---|---|---|---|
| 1 | TheArtifact · 修：富尔顿装置打不出弹（2026-12-18） | 1 / 2 | `2133841590959075328`（本次新文件） |
| 2 | TheArtifact · 修：富尔顿装置打不出弹（2026-12-18） | 2 / 2 | `2133841590959075328`（本次新文件） |
| 3 | The Artifact · 构想笔记（未落地） | 38 / 41 | `2133783880548462592`（既有条目） |
| 4 | The Artifact · 构想笔记（未落地） | 21 / 41 | `2133783880548462592`（既有条目） |

判定：新文件 page 1–2 全覆盖（2/2 页），召回成立；回答要点（`Fulton` 重写 `tick()` 未转交父类 `Weapon.tick()` → `fire_cd` 不递减、`_shoot()` 不被调用；修法为无目标时 `super.tick(...)`；`fulton_unit` 53 项全绿）与原文一致，无幻觉。

## 报错原文

无（upload 与 query 两次调用退出码均为 0，无异常输出）。

## 备注

- 按 SOP：progress=100 不代表已建 RAG 索引，故以命中引用为准（已命中）。
- 本次未做任何 delete/update，未新建专题，未改动仓库代码。
- SOP 活跃 file_id 速查表（`SOP-metaso-upload.md` §1.1）未回填本行——派发范围只含上传与验证；如需登记请主 agent 决定。
