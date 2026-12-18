# Metaso 上传详情 · TheArtifact 装配中心笔记（2026-12-18）

## 结论
- 上传成功 1 次，无报错，无 errCode 500/4002；检索验证命中新文件。

## 参数
- 操作：upload（新建条目，未做 update/delete）
- 目标专题：研究生生活 `topic_id=2109958204902342656`
- dirRootId：`2109958205099474945`
- 本地文件：`C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\TheArtifact-装配中心-生产加装对接-20261218.md`（标题：TheArtifact · 装配中心：生产 / 加装 / 新建 / 对接（2026-12-18））
- 工具：`C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\MetaSo\metaso_tool.py`（Python 3.10.11，metaso_sdk 已装在 site-packages）

## 上传前同名检查
1. 本地检索 `Tools\coworker` 全目录：仅命中本次待传文件自身标题，无历史同名上传记录。
2. RAG 预检查询（`--retries 1`）问题：「TheArtifact 装配中心 生产模块 加装 对接 这份笔记」→ hit_refs=true，返回 44 条引用，全部来自既有文档：
   - `The Artifact · 设计记录`（file_id `2132443097294602240`，218 页）
   - `The Artifact · 构想笔记（未落地）`（file_id `2133783880548462592`，41 页，2026-12-17）
   - `TheArtifact · 锻造间（Forge）完成情况 — 2026-12-13`（file_id `2132089027547238400`）
   - `TheArtifact · 阶段 4 验收通过…（2026-12-02）`（file_id `2127943738650705920`）
   - `The Artifact 暂停交接（2026-12-03）`（file_id `2128486105061998593`）
   - 回答正文明确「搜索结果中缺乏 TheArtifact 装配中心 这一特定实体」，即专题内**无同名条目** → 可安全新建。
3. 未新建专题，未改动其它文件。

## 上传返回 JSON 原文
```json
{"ok": true, "file_id": "2133792546510192640", "fileName": "TheArtifact-装配中心-生产加装对接-20261218.md", "progress": 100, "progress_100": true, "note": null}
```
- 新 file_id：`2133792546510192640`
- progress：100（progress_100=true，脚本内轮询至完成，未超 300s 超时）
- 积分余额（检索前）：1018

## 检索验证
- 等待 30s 索引延迟后，用 1 次查询（`--retries 1`）：
  - 问题：「BuildPlan 端口 吸附 加装 对接」
  - 结果：ok=true，hit_refs=true，balance=1013，sessionId=2133792762028605440
- **命中新文件**：引用 1/2/3 均指向 `TheArtifact · 装配中心：生产 / 加装 / 新建 / 对接`（2026-12-18，共 5 页），file_meta.url = `/api/file/2133792546510192640/preview`
  - 引用 1 → page 2（build_plan.gd 职责、端口重合容差 0.5 px、法线相反判对接、rows/mated_rows、validate 1:1）
  - 引用 2 → page 1（架构分工表：build_plan.gd / player_fleet.gd / cost_model.gd）
  - 引用 3 → page 4（对接 = 分裂逆操作、预演不变账本、merge_records(keep_id, other_id, rows)、不接受与自己对接）
- 回答附带的图片链接也指向新文件：`https://files.metaso.cn/api/file/2133792546510192640/figures?...` → 坐实索引已建立。
- 其它引用（4-10）来自既有「构想笔记」（页 13/14/20/35）与「设计记录」（页 194/195/197），属背景引用，正常。

## 异常/错误码
- 无。未出现 errCode 500（同名冲突）或 errCode 4002（积分不足），重试 0 次。

## 后续可复用
- 该文件后续更新走 `metaso_tool.py update --topic 2109958204902342656 --dir 2109958205099474945 --file-id 2133792546510192640 --file <新路径>`（= 删旧 + 传新，不可逆）。
