# Metaso 上传详情 · TheArtifact docs/IDEAS.md（新建上传）

- 执行时间：2026-12-18 12:38–12:40（Asia/Shanghai）
- 操作：**upload（新建）** —— 查重后确认专题内不存在 `IDEAS.md`，故未走 update
- 专题 topic_id：`2109958204902342656`「研究生生活」（唯一有效专题）
- dirRootId：`2109958205099474945`
- 旧 file_id：**无**（专题内此前没有 IDEAS.md，无需删除任何条目）
- **新 file_id（现役）：`2133783880548462592`**
- Metaso 侧标题：`The Artifact · 构想笔记（未落地）`（取正文首个 H1，共 41 页）
- 工具：`C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\MetaSo\metaso_tool.py`（key 取环境变量 `METASO_API_KEY`）
- SOP：`C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\SOP\SOP-metaso-upload.md`（§2 上传路径）

## 1. 命令原文

```powershell
cd C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\MetaSo
python metaso_tool.py upload --topic 2109958204902342656 --dir 2109958205099474945 --file "c:\Users\Scrooge\Documents\GitHub\TheArtifact\docs\IDEAS.md" --timeout 600
```

## 2. 返回 JSON 原文

```json
{"ok": true, "file_id": "2133783880548462592", "fileName": "IDEAS.md", "progress": 100, "progress_100": true, "note": null}
```

| 项 | 值 |
|---|---|
| ok | true（退出码 0） |
| 新 file_id | `2133783880548462592` |
| fileName | `IDEAS.md` |
| progress | 100（progress_100=true） |
| 失败原因原文 | **无**（未出现 errCode:500 同名冲突 / errCode:4002 积分耗尽） |

## 3. 本地文件指纹

| 项 | 值 |
|---|---|
| 路径 | `c:\Users\Scrooge\Documents\GitHub\TheArtifact\docs\IDEAS.md` |
| 字节数 | 54,925 字节 |
| 行数 | 859 行 |
| MD5 | `2AFF69681EAF7CB14462FA5975C87E48` |
| 最后修改 | 2026-12-18 12:36:08（上传前后未修改本文件，未改任何代码） |

## 4. 查重依据（上传前）

1. 本地上传记录查重：`QUST\Tools\coworker\Mailbox\` 全目录 grep `IDEAS.md` → **0 命中**；SOP §1.1 file_id 速查表无 `IDEAS.md` 条目。TheArtifact 侧历史上只有 `DESIGN.md` 整篇上传（现役 `2132443097294602240`）与若干阶段/W 系列派生笔记。
2. RAG 查重（1 次，`hit_refs=true`，balance 926）：问题「The Artifact 构想笔记 IDEAS.md 富尔顿 捕获通道 精灵球 信标 进化」→ 36 条引用**全部**指向 `2132443097294602240`（《The Artifact · 设计记录》，218 页）；回答明确「未出现文件名或路径 IDEAS.md」「富尔顿/精灵球/信标/进化 在搜索结果中完全未出现」→ 坐实专题内无 IDEAS 内容。
3. 结论：无同名旧条目 → 走 `upload`，未执行任何 delete，未产生重复文档。

## 5. 上传后验证检索（可选，已做）

- 问题：「富尔顿 四层结算 纯函数 随机加成 variant_bonus 只进不退 信标空投」
- `ok=true`，`hit_refs=true`，balance=1021，**8 条引用全部指向新 file_id `2133783880548462592`**，标题《The Artifact · 构想笔记（未落地）》，total_page=41，命中页 2 / 17 / 18 / 24 / 26 / 27 / 30 / 33。
- 结论：**新文件已建立 RAG 索引且可召回**（不是仅 progress=100）。

## 6. 备注

- 本次只做上传；未修改 `docs/IDEAS.md`、未改任何代码、未上传 `DESIGN.md`。
- 后续 update/delete 一律使用 file_id `2133783880548462592`。
- SOP §1.1 速查表未回填（派发未授权修改 SOP 文件），需主 agent 决定是否回填。
