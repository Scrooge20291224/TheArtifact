# Metaso 上传详情：TheArtifact · 无人机两条合法形态 + 结构闸弹体口径

- 时间：2026-12-19
- 操作：upload（新建，非 update）
- 专题 topic_id：`2109958204902342656`（研究生生活）
- 目录 dirRootId：`2109958205099474945`
- 本地文件：`C:\Users\Scrooge\Documents\GitHub\TheArtifact\tools\coworker\Mailbox\theartifact-drone-intent-20261219.md`（原样上传，内容未改动）
- Metaso 返回 file_id：`2133967165307359232`
- fileName：`theartifact-drone-intent-20261219.md`
- progress：100（progress_100 = true）
- note：null

## 原始返回

```json
{"ok": true, "file_id": "2133967165307359232", "fileName": "theartifact-drone-intent-20261219.md", "progress": 100, "progress_100": true, "note": null}
```

## 执行信息

- 工作目录：`c:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\MetaSo`
- 命令：`python metaso_tool.py upload --topic 2109958204902342656 --dir 2109958205099474945 --file "<上述本地文件>"`
- 退出码：0
- METASO_API_KEY：环境变量已存在（沿用前序确认，length=35）
- 同日同专题前序上传（均为独立新文件，未删改）：
  - `theartifact-iff-20261219.md` → `2133960526437818369`
  - `theartifact-module-switch-20261219.md` → `2133965359058915328`
  - `theartifact-module-switch-gate-20261219.md` → `2133966510891077632`
  - 本次 `theartifact-drone-intent-20261219.md` → `2133967165307359232`

## 备注

- 未做 RAG 验证检索（本任务未要求；progress=100% 不等于可立即检索，索引另需 ≥15s）。
- 未触碰旧专题 `2109966417028710400`（已删除）。
- 未上传其它任何文件。
