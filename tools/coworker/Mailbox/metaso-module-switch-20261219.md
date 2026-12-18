# Metaso 上传详情：TheArtifact · 模块开关的结构闸（根必须是活核）

- 时间：2026-12-19
- 操作：upload（新建，非 update）
- 专题 topic_id：`2109958204902342656`（研究生生活）
- 目录 dirRootId：`2109958205099474945`
- 本地文件：`C:\Users\Scrooge\Documents\GitHub\TheArtifact\tools\coworker\Mailbox\theartifact-module-switch-20261219.md`（原样上传，内容未改动）
- Metaso 返回 file_id：`2133965359058915328`
- fileName：`theartifact-module-switch-20261219.md`
- progress：100（progress_100 = true）
- note：null

## 原始返回

```json
{"ok": true, "file_id": "2133965359058915328", "fileName": "theartifact-module-switch-20261219.md", "progress": 100, "progress_100": true, "note": null}
```

## 执行信息

- 工作目录：`c:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\MetaSo`
- 命令：`python metaso_tool.py upload --topic 2109958204902342656 --dir 2109958205099474945 --file "<上述本地文件>"`
- 退出码：0
- METASO_API_KEY：环境变量已存在（沿用上次确认，length=35）
- 与上一次上传（`theartifact-iff-20261219.md` → file_id `2133960526437818369`）同专题、同目录，本次为独立新文件

## 备注

- 未做 RAG 验证检索（本任务未要求；progress=100% 不等于可立即检索，索引另需 ≥15s）。
- 未触碰旧专题 `2109966417028710400`（已删除）。
- 未上传其它任何文件。
