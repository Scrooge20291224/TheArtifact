# Metaso 上传详情 · TheArtifact 出击编队「队长 / 僚机」（2026-12-18）

- 状态：**DONE**
- 动作：upload 1 个新文件（leader-escort）；fulton-fix 判定「已上传且可检索」，未重复上传
- 无 delete / 无 update / 未新建专题

## 1. 参数

| 项 | 值 |
|---|---|
| SOP | `C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\SOP\SOP-metaso-upload.md` §2 |
| 工具 | `c:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\MetaSo\metaso_tool.py`（upload / query 子命令） |
| Python | `C:\Users\Scrooge\AppData\Local\Programs\Python\Python310\python.exe`（3.10.11，metaso_sdk 导入正常） |
| key | 环境变量 `METASO_API_KEY` 已设置（len=35） |
| topic_id | `2109958204902342656`（研究生生活，唯一在用专题） |
| dirRootId | `2109958205099474945` |

## 2. 上传命令与返回（leader-escort）

命令：
```
python metaso_tool.py upload --topic 2109958204902342656 --dir 2109958205099474945 --file "c:\Users\Scrooge\Documents\GitHub\TheArtifact\tools\coworker\Mailbox\theartifact-leader-escort-20261218.md"
```

返回码：**0**

返回 JSON 原文：
```json
{"ok": true, "file_id": "2133858551871836160", "fileName": "theartifact-leader-escort-20261218.md", "progress": 100, "progress_100": true, "note": null}
```

- **file_id：`2133858551871836160`**（后续 update/delete 唯一句柄）
- progress = 100（progress_100=true）
- 无 errCode 500（同名冲突）/ 4002（积分耗尽）
- Metaso 侧解析页数：total_page = 4

## 3. RAG 验证检索（leader-escort）

按 SOP §3.1：progress=100 ≠ 可检索，故等索引后再查。

命令（上传后 Start-Sleep 25s）：
```
python metaso_tool.py query --topic 2109958204902342656 --question "出击编队 队长 僚机" --wait 30
```

返回码：**0**；`ok: true`，`hit_refs: true`，`balance: 944`，`sessionId: 2133858765538070528`

命中引用 3 条，**全部为本文件**，覆盖 page 1 / 2 / 3（total_page 4，第 4 页未命中，不影响结论）：

| # | title | page / total_page | file_id |
|---|---|---|---|
| 1 | TheArtifact · 出击编队改「队长 / 僚机」（2026-12-18） | 2 / 4 | `2133858551871836160` |
| 2 | 同上 | 1 / 4 | `2133858551871836160` |
| 3 | 同上 | 3 / 4 | `2133858551871836160` |

召回内容与原文一致（无幻觉）：队长=玩家亲自驾驶、需活核、全局唯一；僚机=无人、需活无线模块、0..N；带核无无线的一趟只能带一台（旧 bug）；两样都没有不能出击；`default_leader()` 取第一台带活核车；部署界面 ☆ 换队长、无无线车勾选框禁用；货物不占队长位。判定 **HIT / 召回成立**。

## 4. fulton-fix 处置（未重复上传）

- 本地文件：`c:\Users\Scrooge\Documents\GitHub\TheArtifact\tools\coworker\Mailbox\theartifact-fulton-fix-20261218.md`
- 当前 MD5 = `28C3E67D338346F35D6C2425FC87ECBA`，与既有上传详情 `metaso-fulton-20261218.md` 记录的上传前 MD5 **完全一致**（文件未变）
- 既有条目：file_id `2133841590959075328`，progress=100
- 本次检索验证命令：`python metaso_tool.py query --topic 2109958204902342656 --question "富尔顿装置打不出弹 Fulton tick 富尔顿修复" --wait 20`
  - 返回码 0，`hit_refs: true`，balance 949，sessionId 2133858553169707008
  - 命中其 page 1/2 与 2/2（file `/api/file/2133841590959075328/preview`），内容（`Fulton.tick()` 未转交 `super.tick()` → 冷却不递减、`shoot()` 不被调用；修法为无目标时调 `super.tick(...)`）与原文一致
- 结论：**已在库且可检索** → 按派发条件「检索不到才上传」判定跳过，未产生重复条目

## 5. 报错原文

无。upload 与两次 query 退出码均为 0，无 stderr 异常。

## 6. 备注

- 未改动任何工程源码（仅新建本详情文件）。
- SOP §1.1 活跃 file_id 速查表未回填（派发范围只含上传 + 验证）；如需登记建议行：
  `theartifact-leader-escort-20261218.md | 研究生生活 | 2133858551871836160 | 2026-12-18 新建上传（出击编队改队长/僚机；progress=100，检索命中 3 条覆盖 page 1-3/4）`
