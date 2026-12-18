# Metaso 上传记录 · TheArtifact 装配中心修订三（2026-12-18）

- 操作：upload（新建条目）
- topic_id：2109958204902342656（研究生生活）
- dirRootId：2109958205099474945
- 本地文件：C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\TheArtifact-装配中心-修订三-20261218.md（1812 字节，14:30:06）
- 工具：Tools\coworker\MetaSo\metaso_tool.py
- 结果：成功；**file_id = 2133812201124773888**，fileName = TheArtifact-装配中心-修订三-20261218.md，progress = 100
- 错误码：无（未出现 errCode 500 / 4002，未触发重试）

## 1. 上传前同名检查（RAG 检索）

query：`TheArtifact 装配中心 修订三 2026-12-18 近防塔 没有端口 接触即焊 PolyTouch`
--retries 2 --wait 15

命中 20 条引用，均为既有文档，**无「修订三」同名条目**：
- TheArtifact · 装配中心修订（2026-12-18 实测反馈三条）→ file 2133799615531040768，page 1/2
- TheArtifact · 装配中心修订二（2026-12-18 车尾近防塔抓不起来）→ file 2133802109177937920，page 1/2
- TheArtifact · 装配中心：生产 / 加装 / 新建 / 对接 → file 2133792546510192640，page 1/2/4/5
- The Artifact · 设计记录 → file 2132443097294602240，page 160/186/190/192/195/203
- The Artifact · 构想笔记（未落地）→ file 2133783880548462592，page 13/14/40
- The Artifact 暂停交接（2026-12-03）→ file 2128486105061998593，page 1
- TheArtifact · 阶段 22 验收通过…（2026-12-03）→ file 2128375351759028224，page 4
（balance 994，sessionId 2133812127639130112）

## 2. upload 返回 JSON 原文

```json
{"ok": true, "file_id": "2133812201124773888", "fileName": "TheArtifact-装配中心-修订三-20261218.md", "progress": 100, "progress_100": true, "note": null}
```
progress 轮询即时到 100，无需额外等待超时。

## 3. 上传后检索验证（等 25s 索引延迟后）

query：`近防塔 没有端口 接触即焊 PolyTouch`
--retries 3 --wait 20（首轮即命中，未重试）

- hit_refs：true
- **新条目命中：file_id 2133812201124773888，page 1 / 2（total_page 2）**，排名第 1、2 位
- 其余引用：构想笔记 page 40；装配中心修订二 page 2
- balance 989（本次检索扣 5），sessionId 2133812399079276544

回答内容与文档一致：无端口近防塔靠"贴住/接触"判据连接、贴住即"焊住"（提交记录 2 块、重建仍 2 块）、贴不上则退回库存构图不变。RAG 报告"PolyTouch"一词未在结果中出现（该词仅在文档代码路径 `engine/sim/body/poly_touch.gd` 中出现，属命名层面的弱命中，不影响条目命中结论）。

## 4. 结论

条目已建立且可检索（以命中引用为准，progress=100 只是前置条件）。后续如需修订，请用本文 file_id 2133812201124773888 走 update（删旧传新），勿猜 id。
