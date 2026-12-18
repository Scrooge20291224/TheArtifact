# Metaso 上传详情 · TheArtifact 装配中心修订二（2026-12-18）

## 1. 操作参数
- 操作：**upload（新建条目）**
- topic_id：`2109958204902342656`（研究生生活）
- dirRootId：`2109958205099474945`
- 本地文件：`C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\TheArtifact-装配中心-修订二-20261218.md`
- 工具：`C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\MetaSo\metaso_tool.py`
- SOP：`C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\SOP\SOP-metaso-upload.md`

## 2. 上传前同名预查（1 次 query）
命令：`query --topic 2109958204902342656 --question "TheArtifact 装配中心修订二 20261218 车尾近防塔抓不起来 这份文档是否存在" --retries 1`
- 结果：`hit_refs=true`，但模型回答明确"**搜索结果中不存在**标题为「TheArtifact 装配中心修订二 20261218 车尾近防塔抓不起来」的文档"。
- 相关但不同名的既有条目（不构成同名冲突，故按任务要求**新建**而非 update）：
  - `TheArtifact · 装配中心修订（2026-12-18 实测反馈三条）` — file_id `2133799615531040768`（2 页）
  - `TheArtifact · 装配中心：生产 / 加装 / 新建 / 对接` — file_id `2133792546510192640`（5 页）
  - `The Artifact · 设计记录` — file_id `2132443097294602240`（218 页）
- 本地文件 H1 为「TheArtifact · 装配中心修订二（2026-12-18 车尾近防塔抓不起来）」，与上述条目标题不同，无同名冲突风险。

## 3. 上传结果（file_id 记录）
命令：`upload --topic 2109958204902342656 --dir 2109958205099474945 --file "<本地文件>" --timeout 300`

返回 JSON 原文：
```json
{"ok": true, "file_id": "2133802109177937920", "fileName": "TheArtifact-装配中心-修订二-20261218.md", "progress": 100, "progress_100": true, "note": null}
```

- **file_id：`2133802109177937920`**（后续更新/删除唯一句柄）
- fileName：`TheArtifact-装配中心-修订二-20261218.md`
- progress：100（脚本内轮询 update_progress 至 100，未触达 300s 超时）
- 错误码：**无**（未出现 errCode 500 / 4002；无需重试，重试次数 0）
- 退出码 0

## 4. 检索验证（1 次 query，等待 ≥15s 索引延迟后执行）
命令：`Start-Sleep 25s; query --topic 2109958204902342656 --question "近防塔 长按 装配 命中 局部坐标 接缝半径 修法" --retries 2 --wait 20`

- `ok=true`，`hit_refs=true`，退出码 0，balance 997
- **命中新文件引用页码：page 1 / 2（total_page 2 = 2/2 页全覆盖）**，两页 refer_id 均为 1，指向 `/api/file/2133802109177937920/preview`（即本次上传文件）
- 其余引用：`The Artifact 暂停交接（2026-12-03）` page 1（弱相关）、`The Artifact · 设计记录` page 38（弱相关）
- 答案内容与本地笔记一致：坐标反变换缺失（`m.local_xform.affine_inverse()`）、`PICK_RADIUS=18` 过大、`SEAM_PRIORITY_RADIUS=6`、按住车上模块直接进改装、状态栏文案、"按住车上模块=改装（拿起/拖走/点一下=拆下）"、近防塔 26×26 / 离接缝 12 px、88 项 PASS / 全量 17 个测试场景、`docs/DESIGN.md` §26.14.7 —— 均被正确引用，未见幻觉数字。

## 5. 合规声明
- 未新建专题、未删除/更新任何其它文件、未改动本地源文件。
- 唯一副作用：专题内新增 1 个条目（file_id `2133802109177937920`）。
