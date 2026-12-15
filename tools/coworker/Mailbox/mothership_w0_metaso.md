# Metaso 上传详情 · 母舰 W0 船壳落地（2026-12-15）

- 执行时间：2026-12-15（Asia/Shanghai）
- 操作：**upload（新建）**——上传前 RAG 查重确认专题内**无**同名文档，故未走 update
- 专题 topic_id：`2109958204902342656`「研究生生活」（唯一有效专题）
- dirRootId：`2109958205099474945`
- **docId / file_id（现役）：`2132526900597657600`**
- **Metaso 侧标题：母舰 W0 船壳落地（2026-12-15）**（取正文首个 H1；article_type=技术文档，3 页）
- 是否命中检索：**是**（详见 §2，3 条引用覆盖新文件 p1/p2/p3）
- 失败原因原文：**无**（两次调用均 ok=true、退出码 0）

## 0. 路径勘误（关键发现，请主 agent 知悉）

派发消息给的路径在本仓库下**不存在**：
- `c:\...\TheArtifact\tools\coworker\SOP\SOP-metaso-upload.md` → 不存在
- `c:\...\TheArtifact\tools\coworker\MetaSo\metaso_tool.py` → 不存在（该目录仅有 `Mailbox\` 两个历史详情文件）

实际工具与 SOP 在 QUST 仓：
- 工具：`c:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\MetaSo\metaso_tool.py`（key 取环境变量 METASO_API_KEY，本次已确认 KEY_SET）
- SOP：`c:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\SOP\SOP-metaso-upload.md`、`SOP-metaso-rag.md`

本次按历史 Mailbox 记录（`metaso_upload_s2510_20261214-1951.md`）定位到 QUST 工具后执行。

## 1. 正文来源

- `DESIGN.md` 第 3888–3915 行「⑥ W0 实现落地（2026-12-15）」原文（小节要点逐条保留）。
- `DESIGN.md` §25.10 表格 W0 行（第 3825 行）摘要，作为文档开头的「对应条目」说明。
- 追加验收结论：19 条单测 / 6 条冒烟 / 现状数字 / 关键文件四项（按派发消息给定口径）。
- **未上传整篇 DESIGN.md**。
- 本次上传用的正文副本（临时文件，留存备查）：`C:\Users\Scrooge\AppData\Local\Temp\metaso_mothership_w0_20261215.md`

## 2. 上传前查重（判断新建 / 覆盖）

```powershell
cd C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\MetaSo
python metaso_tool.py query --topic 2109958204902342656 --question "母舰 W0 船壳落地 HullArtifact hull_artifact.gd mothership.json 2026-12-15" --retries 1
```

- 结果：`hit_refs=true`，5 条引用**全部**指向 `2132443097294602240`（`DESIGN.md`／Metaso 侧标题「The Artifact · 设计记录」，p195/210/212/214/215，total_page=218）。
- 回答原文关键句：「搜索结果中未直接提及 "HullArtifact" 或 "hull_artifact.gd" 的具体代码实现细节」→ 说明 §25.11 ⑥ 尚未进入知识库（上次 DESIGN 上传为 2026-12-14 19:51，早于本次实现）。
- 结论：专题内无同名独立文档 → 走 upload 新建。

## 3. 上传命令与返回

```powershell
cd C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\MetaSo
python metaso_tool.py upload --topic 2109958204902342656 --dir 2109958205099474945 --file "C:\Users\Scrooge\AppData\Local\Temp\metaso_mothership_w0_20261215.md" --timeout 300
```

返回 JSON 原文：

```json
{"ok": true, "file_id": "2132526900597657600", "fileName": "metaso_mothership_w0_20261215.md", "progress": 100, "progress_100": true, "note": null}
```

> 注：`fileName` 是本地临时文件名；Metaso 侧展示标题由正文首个 H1 决定，实测已是「母舰 W0 船壳落地（2026-12-15）」，无需改名。

## 4. 上传后验证检索（progress=100 ≠ 可检索）

等 45s 索引延迟后查询：

```powershell
python metaso_tool.py query --topic 2109958204902342656 --question "母舰 W0 船壳落地 验收 19 条单测 6 条冒烟 300 帧位移 0.000 px 小车停在外壳内缘 794.3 55 块模块 质量 558.4" --retries 3 --wait 20
```

| 项 | 值 |
|---|---|
| ok | true |
| hit_refs | **true** |
| balance | 1021 |
| sessionId | 2132527200715444224 |
| 引用 1 | `母舰 W0 船壳落地（2026-12-15）` file `2132526900597657600`，page 3 / total_page 3 |
| 引用 2 | 同上，page 1 / 3 |
| 引用 3 | 同上，page 2 / 3 |
| 引用 4 | `The Artifact · 设计记录` file `2132443097294602240`，page 215 / 218（§25.10 W0 行，属预期） |

命中核对（回答原文可直接对上本次正文）：
- 单测 19 条全过、冒烟 6 条全过；
- 空场 300 帧位移 0.000 px；小车开 1294 px 后停在外壳内缘 x=794.3，支撑关系成立；
- 55 块模块（46 墙 + 9 甲板）、总质量 558.4、1800×1800 单层、无核心无推进器；
- 外壳 150×80 / armor、甲板 546×546；
- 关键文件四项（`artifact/hull_artifact.gd`、`content/data/mothership.json`、`content/prefabs/mothership.gd`、`systems/cost_model.gd`）全部被召回。

→ **新文档 3 页全部被索引且可召回**，验收通过。

## 5. 备注

- 未修改、未删除 TheArtifact 仓库任何既有文件；仅在 `tools/coworker/Mailbox/` 新增本详情文件。
- 本次只新建独立小节文档，**未更新** `DESIGN.md` 在 Metaso 的整篇副本（file_id `2132443097294602240` 仍是 2026-12-14 版，缺 §25.11 ⑥ 全文）。若需整篇同步，需另行 update（会删旧传新，须主 agent/用户授权）。
- 后续对本文件的 update/delete 请用 file_id `2132526900597657600`；SOP §1.1 速查表未回填（派发未授权改 SOP）。
