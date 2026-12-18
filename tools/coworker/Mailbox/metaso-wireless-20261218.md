# Metaso 上传详情 · TheArtifact 幽灵无线模块更正（2026-12-18）

- 状态：**PASS**
- 动作：upload 新文件（未 delete / 未 update 任何旧条目）

## 1. 参数

| 项 | 值 |
|---|---|
| 本地文件 | `C:\Users\Scrooge\Documents\GitHub\TheArtifact\tools\coworker\Mailbox\theartifact-wireless-fix-20261218.md`（1,584 字节，原文逐字节上传，未改写） |
| topic_id | `2109958204902342656`（研究生生活） |
| dirRootId | `2109958205099474945` |
| 工具 | `C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\MetaSo\metaso_tool.py`（`upload` 子命令） |
| 环境变量 | `METASO_API_KEY` 已设置（len=35，走脚本默认读取） |

## 2. 上传结果

```json
{"ok": true, "file_id": "2133832157269848064", "fileName": "theartifact-wireless-fix-20261218.md", "progress": 100, "progress_100": true, "note": null}
```

- **file_id：`2133832157269848064`**（后续 update/delete 的唯一句柄）
- progress：**100**（脚本内置轮询至 100，progress_100=true）
- Metaso 侧标题取正文 H1：`TheArtifact · 更正：进关后车尾那块"幽灵无线模块"`；总页数 2
- 未触发 `errCode:500`（同名冲突）等任何错误

## 3. 定向检索验证

命令：`python metaso_tool.py query --topic 2109958204902342656 --question "无线模块 幽灵 出厂清单"`（上传后间隔 20s）

```json
{"ok": true, "hit_refs": true, "balance": 957, "sessionId": 2133832309617586176}
```

命中引用 7 条，其中**本文件 2 条，覆盖 page 1–2（2/2 页全覆盖）**：

| # | 文件 | 页 | file_meta.url |
|---|---|---|---|
| 1 | 本更正笔记 | 1/2 | `/api/file/2133832157269848064/preview` |
| 2 | 本更正笔记 | 2/2 | `/api/file/2133832157269848064/preview` |
| 3 | The Artifact · 设计记录（218 页） | 142 | `/api/file/2132443097294602240/preview` |
| 4 | 同上 | 120 | 同上 |
| 5 | 同上 | 214 | 同上 |
| 6 | The Artifact ADR-001 · 控制归属与控制子图 | 16/24 | `/api/file/2128482821212028928/preview` |
| 7 | The Artifact ADR-002 · 信号打击 | 1/3 | `/api/file/2128484121006915584/preview` |

回答正文可核对原文关键事实：`core:wl1_link` 凭空补到车尾、`player_demo` 出厂清单真加一块并挂近防塔 `rear` 口、包围盒 154×50 → 178×50 —— 与本笔记一致，可判为**召回成功且数值正确**。

## 4. 报错原文

无（upload / query 均 `ok: true`，退出码 0）。

## 5. 备注

- 按派发要求**未删除**今天已上传的「TheArtifact 出厂构建改端口制」旧条目，本次为纯新增。
- 未新建专题。
- QUST 侧 `SOP-metaso-upload.md` §1.1 活跃 file_id 速查表**未回填**（任务限定只做上传+验证，未授权改该仓库文件）；如需回填，行内容：`theartifact-wireless-fix-20261218.md | 研究生生活 | 2133832157269848064 | 2026-12-18 新建上传（幽灵无线模块更正；progress=100，检索命中 2 条覆盖 2/2 页）`。
