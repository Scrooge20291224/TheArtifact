# Metaso 上传 + RAG 验证详情（2026-12-18）

## 1. 操作
- 操作类型：**upload**（新建上传，非 update）
- 目标专题 topic_id：`2109958204902342656`（研究生生活）
- dirRootId：`2109958205099474945`
- 本地文件：`c:\Users\Scrooge\Documents\GitHub\TheArtifact\tools\coworker\Mailbox\theartifact-dock-and-escort-20261218.md`（3.5 KB，45 行）
- 依据 SOP：`C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\SOP\SOP-metaso-upload.md`（上传）+ `SOP-metaso-rag.md`（验证检索）
- 解释器：`C:\Users\Scrooge\AppData\Local\Programs\Python\Python310\python.exe`（`METASO_API_KEY` 已存在）

## 2. 上传命令与返回
```
cd C:\Users\Scrooge\Documents\GitHub\QUST\Tools\coworker\MetaSo
python metaso_tool.py upload --topic 2109958204902342656 --dir 2109958205099474945 --file "c:\Users\Scrooge\Documents\GitHub\TheArtifact\tools\coworker\Mailbox\theartifact-dock-and-escort-20261218.md"
```
返回码：**0**

原始返回 JSON：
```json
{"ok": true, "file_id": "2133950316809822208", "fileName": "theartifact-dock-and-escort-20261218.md", "progress": 100, "progress_100": true, "note": null}
```

- **file_id（后续更新/删除唯一句柄）：`2133950316809822208`**
- fileName：`theartifact-dock-and-escort-20261218.md`
- progress：100（`progress_100=true`）
- Metaso 侧标题取正文首个 H1：`TheArtifact · 修：确认对接按钮不可用 + 僚机规则收紧（2026-12-18 第二次修订）`，共 **3 页**
- 未出现坑 7「同名冲突 errCode 500」，也未见坑 5「积分已用完 errCode 4002」→ 上传一次成功

## 3. RAG 验证检索

### 3.1 关键词一：「确认对接 按钮 禁用」
```
python metaso_tool.py query --topic 2109958204902342656 --question "确认对接 按钮 禁用"
```
返回码：0 · `hit_refs=true` → **HIT** · balance 939 · sessionId 2133950417565655040

命中引用（title / page）：
1. TheArtifact · 修：确认对接按钮不可用 + 僚机规则收紧（2026-12-18 第二次修订） / p1（新文件，file 2133950316809822208）
2. 同上 / p3（新文件）
3. 同上 / p2（新文件）
4. The Artifact · 设计记录 / p95（file 2132443097294602240）
5. TheArtifact · 装配中心：生产 / 加装 / 新建 / 对接 / p4（file 2133792546510192640）
6. The Artifact 暂停交接（2026-12-03） / p1（file 2128486105061998593）

→ 新文件 **3/3 页全覆盖**；答案复述了 `_dock_confirm.disabled = not _dock.rows.is_empty()` 判断写反的根因、修法 `= _dock.rows.is_empty()`、以及「空预演 → 灰 / 预演就绪 → 可点 / 取消 → 又灰」三态。

### 3.2 关键词二：「僚机 带核 不能配对」
```
python metaso_tool.py query --topic 2109958204902342656 --question "僚机 带核 不能配对"
```
返回码：0 · `hit_refs=true` → **HIT** · balance 936 · sessionId 2133950457110597632

命中引用（title / page）：
1. TheArtifact · 修：确认对接按钮不可用 + 僚机规则收紧（2026-12-18 第二次修订） / p2（新文件）
2. 同上 / p1（新文件）
3. 同上 / p3（新文件）
4. TheArtifact · 出击编队改「队长 / 僚机」（2026-12-18） / p2（file 2133858551871836160）
5. TheArtifact · 装配中心修订三（更正）：没有裸露接口就不能对接 / p3（file 2133815482710482944）
6. 出击编队改「队长 / 僚机」 / p1
7. 出击编队改「队长 / 僚机」 / p3
8. The Artifact · 设计记录 / p144
9. The Artifact · 设计记录 / p73
10. The Artifact · 设计记录 / p74
11. The Artifact ADR-001 · 控制归属与控制子图 / p6（file 2128482821212028928）
12–16. The Artifact · 设计记录 / p154、p94、p83、p163、p158

→ 新文件 **3/3 页全覆盖且排在引用前 3 位**；答案准确给出 `escort = (cores == 0) and wireless`、「有核心只能当主控机/队长」、「队长没活无线模块 → 整队带不了僚机」、「都有或都没有」的边界，并援引「控制权排他性」作为底层机制。

## 4. 结论
- 上传成功，progress=100，file_id = `2133950316809822208`。
- 两个指定关键词均 **hit_refs=true**，且新文件 3 页全部被引用 → 可检索性已坐实（非仅 progress=100）。
- 未改动任何工程源码；本文件为唯一新增产物（详情记录）。

## 5. 余额
- 验证检索消耗 2 次：939 → 936（上传本身不耗 RAG 余额）。
