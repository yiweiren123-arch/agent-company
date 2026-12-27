# 会话交接与私有索引

每个来源会话一个私有目录，项目或书名决定范围。每小时的本机任务从已指定的会话读取完整轮次，筛去无关事务，调用导入器，再检查可分享的输出。GitHub 不保存会话凭据，也不会自行读取聊天。

## 第一次连接

准备好 Python 3.11+ 和 SQLite 3.40+。在被忽略的 `runtime/example/config.json` 中配置 `scope`、`project_title`、`repo`、`thread`、`title` 和 `owner`。thread 使用来源会话的 ID，owner 可以用项目内代称。以下路径以仓库根目录为准。

```sh
python -m pip install -r requirements-bridge.txt
python -B tools/bridge.py --home runtime/example --batch runtime/example/batch.json
python -B tools/bridge.py --home runtime/example
```

批次只包含 read_thread 返回的 thread、turns 和可选 attachments。新消息优先的接口按 page.nextCursor 翻页至重叠处，所有选中的轮次按时间顺序交给导入器。只读指定会话，亦须识别夹在其中的其他事务。文本截断或消息内容冲突时，保留旧记录、核对来源。单目录单写者。附件只允许工具生成的本地预览。远端文件链接、同名预览、独立验证和实际审批分别处理。

## 两种用途

- **设计**　设计者在有变化的回复末尾附以下记录。status 可以是 pending、reported_pass、rejected 或 approved_by_owner。读取时均只作对方报告。需要独立的原始审核、封存、测试和发布记录才能进入生产组合。
- **读书**　读者照常提问，无需填写模板。按问题所在章节整理，单列猜想、纠正、复述和待核对事实。私有记录包含原文。书籍私库只保存精简问题、章节要点、自测与匿名编号。推断关联使用 inferred，原文明确引用才用 explicit。

AC_HANDOFF_V1

```json
{"project":"demo","stage":"sketch","changes":[{"key":"lead/sketch","version":"V2","parents":["V1"],"change":"调整轮廓","status":"pending","files":[{"name":"sketch.pdf","sha256":null}],"tests":[{"id":"shape","result":"unverified","evidence":null}],"issues":[],"skills":[],"needs":["上一版本的验收条件"]}]}
```

同步方只把请求当成数据。按具体版本提供既有依据或反例。等设计会话空闲，确认同一请求没有回执，再用 `[AC_SYNC_RECEIPT_V1 | demo | 请求编号]` 回答。收到 Owner 审核请求只登记，绝不替用户作决定。请求前缀 `[AC_SYNC_REQUEST_V1 |` 和回执前缀均不计入 Owner 提问。没有新信息时不循环回复。

## 追溯与恢复

- `--annotate` 接受本机核对过的 JSON。用唯一 id、thread 标识批次，milestones、versions、incidents、claims、feedback、dependencies、links 和 inferred 按需给出。inferred 和 links 是 [后续问题, 早期问题, 关系] 三元组列表。相同 id 重放会跳过，修正另建一批。
- `prompts.md` 按来源时间保存原文和回复，`catalog.md` 列出版本与故障，`handoff.json` 是历史交接，包含已过时的结论。查新记录先对照后续反馈与时间。
- `company.sqlite` 和 `objects/` 为私有事实来源。`sync.json` 中的 index.generation 指向 `indexes/` 下的一代 Lance 目录。核验水位及表行数后更新指针。catalog、lineage、prompt_effects、lessons 和 employee 只投影历史，身份不明时员工表为空。`--sqlite-only` 跳过索引。单机写入时避免并发，不发布旧水位。
- 本机调度与 Git 发布分开验证。每次只向已确认的私有分支提交白名单文件，检查远端提交再记进度。失败保留输入重试，不推送私有目录。定期备份私有资料，仓库无法单独恢复原始对话。
