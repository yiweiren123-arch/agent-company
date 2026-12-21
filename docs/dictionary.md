# 数据字典 · RFC 0001

27 张 SQLite 业务表，57 组外键，9 个视图，6 张 Lance 投影。由 [DDL](../schema/company.sql) 与 [投影契约](../schema/lance.json) 生成。

PK 后的数字表示复合主键顺序。时间以 UTC 保存。每一条关系都列出完整列组，包含空间键。枚举、约束和触发器以 DDL 为准。

**边界**　[scopes](#scopes) · [actors](#actors) · [memberships](#memberships) · [events](#events)

**需求**　[sessions](#sessions) · [prompts](#prompts) · [prompt_links](#prompt_links) · [milestones](#milestones) · [tasks](#tasks) · [task_prompts](#task_prompts) · [prompt_refs](#prompt_refs)

**执行**　[employee_events](#employee_events) · [runs](#runs) · [run_inputs](#run_inputs) · [handoffs](#handoffs)

**成果**　[items](#items) · [versions](#versions) · [version_links](#version_links) · [seals](#seals)

**验收**　[checks](#checks) · [reviews](#reviews) · [incidents](#incidents) · [incident_actions](#incident_actions)

**发布**　[transfers](#transfers) · [publications](#publications) · [deliveries](#deliveries) · [delivery_items](#delivery_items)

**Lance**　[lance_catalog](#lance_catalog) · [lance_lineage](#lance_lineage) · [lance_employee](#lance_employee) · [lance_prompt_effects](#lance_prompt_effects) · [lance_lessons](#lance_lessons) · [lance_embeddings](#lance_embeddings)

## 边界

### scopes

一家公司及其项目，每个空间拥有独立的命名和权限范围。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间标识。公司固定为 org，项目使用稳定 ID |
| `kind` | `TEXT` | 必填 | 空间类型 |
| `slug` | `TEXT` | 必填 | 供命令行使用的短名 |
| `title` | `TEXT` | 必填 | 显示名称 |
| `repo_uri` | `TEXT` | 必填 | 不带凭据的仓库标识 |

- 唯一组合　(repo_uri)
- 唯一组合　(slug)

### actors

人与 Agent 的公司身份。名称允许改变，ID 永不复用。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `actor_id` | `TEXT` | PK1 | 公司范围内的稳定 ID |
| `kind` | `TEXT` | 必填 | 人类项目负责人或 Agent 员工 |
| `display_name` | `TEXT` | 必填 | 当前显示名 |
| `created_at` | `TEXT` | 必填 | 身份创建时间 |

### memberships

哪些身份能进入哪些空间。退出只标记失效，历史记录继续有效。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 授权空间 |
| `actor_id` | `TEXT` | PK2 | 被授权主体 |
| `access` | `TEXT` | 必填 | 当前权限级别 |
| `active` | `INTEGER` | 必填 / 默认 1 | 当前授权是否生效 |

- (scope_id) → [scopes](#scopes) (scope_id)
- (actor_id) → [actors](#actors) (actor_id)

### events

采集幂等与下游同步日志。同一事务保存来源及投影变更清单。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `event_no` | `INTEGER` | PK1 | 全局单调水位 |
| `scope_id` | `TEXT` | 必填 | 事件空间 |
| `source_key` | `TEXT` | 必填 | 来源系统、会话、消息、修订及事件类型组成的去重键 |
| `event_type` | `TEXT` | 必填 | 输入、成员变更、登记、审批、交付或结束等类型 |
| `payload_ref` | `TEXT` | 必填 | 私有事件摘要与受影响记录清单的定位符 |
| `payload_sha256` | `TEXT` | 必填 | 可用于检测相同 ID 的不同内容 |
| `captured_at` | `TEXT` | 必填 | 接收时间 |

- 唯一组合　(scope_id, source_key)
- (scope_id) → [scopes](#scopes) (scope_id)

## 需求

### sessions

对话容器。一次会话可以跨里程碑，标题不能用作身份。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 所属空间 |
| `session_id` | `TEXT` | PK2 | 归一化的会话 ID |
| `source` | `TEXT` | 必填 | 来源系统与实例 |
| `external_id` | `TEXT` | 必填 | 来源会话 ID |
| `title` | `TEXT` | 必填 | 最近一次同步的会话名 |
| `start_reason` | `TEXT` | 可空 | 开始目的，未知可空 |
| `end_reason` | `TEXT` | 可空 | 结束或中断原因，未知可空 |
| `started_at` | `TEXT` | 可空 | 来源开始时间 |
| `ended_at` | `TEXT` | 可空 | 结束时间。未知或未结束时为空 |
| `state` | `TEXT` | 必填 | 会话状态 |

- 唯一组合　(scope_id, source, external_id)
- (scope_id) → [scopes](#scopes) (scope_id)

### prompts

一条 Owner 输入只入账一次。原话通过受限内容引用访问。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `prompt_id` | `TEXT` | PK2 | 内部消息 ID |
| `session_id` | `TEXT` | 必填 | 所属会话 |
| `source_msg_id` | `TEXT` | 必填 | 来源消息或编辑修订 ID |
| `seq` | `INTEGER` | 必填 | 来源会话内稳定顺序 |
| `owner_id` | `TEXT` | 必填 | 作者 ID |
| `author_label` | `TEXT` | 必填 | 当时显示名 |
| `session_label` | `TEXT` | 必填 | 当时会话名 |
| `body_ref` | `TEXT` | 必填 | 私有原文或可核实的脱敏副本定位符 |
| `body_sha256` | `TEXT` | 必填 | 对应保存内容的摘要 |
| `sent_at` | `TEXT` | 可空 | 原始发送时间，未知不可用导入时间冒充 |
| `captured_at` | `TEXT` | 必填 | 采集时间 |
| `sensitivity` | `TEXT` | 必填 | 读取和导出级别 |

- 唯一组合　(scope_id, session_id, seq)
- 唯一组合　(scope_id, session_id, source_msg_id)
- (scope_id, session_id) → [sessions](#sessions) (scope_id, session_id)
- (scope_id, owner_id) → [memberships](#memberships) (scope_id, actor_id)

### prompt_links

跨消息语义关系，包括跨会话纠正。时间相邻不自动代表因果。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `from_prompt` | `TEXT` | PK2 | 后来的消息 |
| `to_prompt` | `TEXT` | PK3 | 关联的原消息 |
| `relation` | `TEXT` | PK4 | 消息关系 |
| `basis` | `TEXT` | 必填 | 直接引用、推断或确认 |

- (scope_id, from_prompt) → [prompts](#prompts) (scope_id, prompt_id)
- (scope_id, to_prompt) → [prompts](#prompts) (scope_id, prompt_id)

### milestones

一次可复盘的交付目标，允许跨会话。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `milestone_id` | `TEXT` | PK2 | 里程碑 ID |
| `title` | `TEXT` | 必填 | 名称 |
| `outcome` | `TEXT` | 必填 | 验收目标与成功口径 |
| `opened_by` | `TEXT` | 必填 | 发起消息 |
| `opened_at` | `TEXT` | 必填 | 开始时间 |
| `closed_at` | `TEXT` | 可空 | 关闭时间 |
| `close_reason` | `TEXT` | 可空 | 完成、撤销或被替代的依据 |

- (scope_id, opened_by) → [prompts](#prompts) (scope_id, prompt_id)

### tasks

可独立验收的一次工作。变更需求用后续消息或新任务追踪。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `task_id` | `TEXT` | PK2 | 任务 ID |
| `milestone_id` | `TEXT` | 可空 | 所属里程碑，咨询可为空 |
| `parent_task_id` | `TEXT` | 可空 | 上层任务 |
| `module` | `TEXT` | 必填 | 模块短名 |
| `goal` | `TEXT` | 必填 | 要实现的结果 |
| `acceptance` | `TEXT` | 必填 | 可观察的验收标准 |
| `protected_scope` | `TEXT` | 必填 | 不允许改变的内容 |
| `state` | `TEXT` | 必填 | 当前状态 |

- (scope_id) → [scopes](#scopes) (scope_id)
- (scope_id, milestone_id) → [milestones](#milestones) (scope_id, milestone_id)
- (scope_id, parent_task_id) → [tasks](#tasks) (scope_id, task_id)

### task_prompts

多对多。一条消息可同时批准旧成果、发起新工作和追问交付。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `task_id` | `TEXT` | PK2 | 被影响任务 |
| `prompt_id` | `TEXT` | PK3 | 关联输入 |
| `intent` | `TEXT` | PK4 | 对该任务的具体意图 |

- (scope_id, task_id) → [tasks](#tasks) (scope_id, task_id)
- (scope_id, prompt_id) → [prompts](#prompts) (scope_id, prompt_id)

### prompt_refs

消息直接引用的版本或历史回复，缺失执行细节时仍能保留可核实的来源。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `prompt_id` | `TEXT` | PK2 | Owner 消息 |
| `version_id` | `TEXT` | PK3 | 附件、提及的对象或回复 |
| `relation` | `TEXT` | PK4 | 关系类型，不能替代正式审核 |
| `source_ref` | `TEXT` | 必填 | 原始出处 |

- (scope_id, prompt_id) → [prompts](#prompts) (scope_id, prompt_id)
- (scope_id, version_id) → [versions](#versions) (scope_id, version_id)

## 执行

### employee_events

公司任用与项目岗位历史，追加事件。换配置、离任、停用和恢复都保留理由。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `event_no` | `INTEGER` | PK1 | 决策记录序号 |
| `scope_id` | `TEXT` | 必填 | 公司或项目 |
| `employee_id` | `TEXT` | 必填 | 员工身份 |
| `state` | `TEXT` | 必填 | 本空间的任用状态 |
| `profile_id` | `TEXT` | 可空 | 角色、职责、模型偏好和交接要求的配置版本 |
| `decided_by` | `TEXT` | 必填 | 作出决策的成员 |
| `reason` | `TEXT` | 必填 | 事实与可观察理由 |
| `evidence_id` | `TEXT` | 可空 | 关联复核证据 |
| `prompt_id` | `TEXT` | 可空 | 触发决策的 Owner 消息，初始化可空 |
| `recorded_at` | `TEXT` | 必填 | 变更时间 |

- 唯一组合　(scope_id, employee_id, event_no)
- (scope_id, employee_id) → [memberships](#memberships) (scope_id, actor_id)
- (scope_id, profile_id) → [seals](#seals) (scope_id, version_id)
- (scope_id, decided_by) → [memberships](#memberships) (scope_id, actor_id)
- (scope_id, evidence_id) → [versions](#versions) (scope_id, version_id)
- (scope_id, prompt_id) → [prompts](#prompts) (scope_id, prompt_id)

### runs

一次 Agent 执行或一轮复核。重试生成新的 run，锁定当时岗位和环境。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `run_id` | `TEXT` | PK2 | 执行 ID |
| `task_id` | `TEXT` | 必填 | 所属任务 |
| `trigger_id` | `TEXT` | 必填 | 可追溯的 Owner 根输入 |
| `trigger_intent` | `TEXT` | 必填 | 触发本轮的具体意图 |
| `employee_id` | `TEXT` | 必填 | 执行者 |
| `employee_event` | `INTEGER` | 必填 | 执行时的任用快照 |
| `parent_run` | `TEXT` | 可空 | 调度本次工作的父执行 |
| `purpose` | `TEXT` | 必填 | 本轮职责 |
| `model_ref` | `TEXT` | 必填 | 实际模型和配置标识 |
| `harness_ref` | `TEXT` | 必填 | 工具、提示模板和运行环境的固定清单 |
| `started_at` | `TEXT` | 必填 | 开始时间 |
| `ended_at` | `TEXT` | 可空 | 结束时间 |
| `state` | `TEXT` | 必填 | 执行状态 |
| `tokens` | `INTEGER` | 可空 | 可用时记录消耗，未知留空 |
| `outcome` | `TEXT` | 可空 | 结果或中止原因 |

- 唯一组合　(scope_id, employee_id, run_id)
- 唯一组合　(scope_id, task_id, run_id)
- (scope_id, task_id, trigger_id, trigger_intent) → [task_prompts](#task_prompts) (scope_id, task_id, prompt_id, intent)
- (scope_id, employee_id, employee_event) → [employee_events](#employee_events) (scope_id, employee_id, event_no)
- (scope_id, parent_run) → [runs](#runs) (scope_id, run_id)

### run_inputs

实际使用的版本清单。区分已批准的生产输入、候选和缺陷反例。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `run_id` | `TEXT` | PK2 | 消费该输入的执行 |
| `version_id` | `TEXT` | PK3 | 精确输入版本 |
| `usage` | `TEXT` | PK4 | 使用目的 |

- (scope_id, run_id) → [runs](#runs) (scope_id, run_id)
- (scope_id, version_id) → [versions](#versions) (scope_id, version_id)

### handoffs

委派、复核和退回的通信依据。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `handoff_id` | `TEXT` | PK2 | 交接 ID |
| `sender_run` | `TEXT` | 必填 | 发起执行 |
| `receiver_run` | `TEXT` | 必填 | 接手执行 |
| `instruction_ref` | `TEXT` | 必填 | 交接原文或受限定位符 |
| `contract` | `TEXT` | 必填 | 预期产物、禁止修改项与验收口径 |
| `recorded_at` | `TEXT` | 必填 | 交接时间 |

- (scope_id, sender_run) → [runs](#runs) (scope_id, run_id)
- (scope_id, receiver_run) → [runs](#runs) (scope_id, run_id)

## 成果

### items

逻辑对象。美术、功能、技能、用例和岗位使用同一套版本机制。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `item_id` | `TEXT` | PK2 | 对象 ID，跨版本不变 |
| `kind` | `TEXT` | 必填 | 对象类型 |
| `item_key` | `TEXT` | 必填 | 稳定的精确查询键，包含模块和适用范围 |
| `title` | `TEXT` | 必填 | 人可读标题 |

- 唯一组合　(scope_id, item_key)
- (scope_id) → [scopes](#scopes) (scope_id)

### versions

不可变修订。一个文件或一份完整清单加内容摘要。允许只有来源、暂未取回原件的历史记录。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `version_id` | `TEXT` | PK2 | 稳定版本 ID |
| `item_id` | `TEXT` | 必填 | 所属逻辑对象 |
| `label` | `TEXT` | 必填 | 展示版本号，仅在对象内唯一 |
| `revision_no` | `INTEGER` | 可空 | 同一对象内的版本顺序，历史顺序未知时留空 |
| `origin` | `TEXT` | 必填 | 生成、历史导入、初始化、采用或上提 |
| `run_id` | `TEXT` | 可空 | 生成该版本的执行记录，未知不编造 |
| `source_ref` | `TEXT` | 必填 | 来源消息、提交、运行或受限交换凭据 |
| `uri` | `TEXT` | 可空 | 固定到提交或内容地址的文件或清单 |
| `sha256` | `TEXT` | 可空 | 对实际文件或清单计算的内容摘要 |
| `facets` | `TEXT` | 必填 / 默认 '{}' | 本版本的品种、年龄、动作或适用条件等 |
| `summary` | `TEXT` | 必填 | 改动和理由 |
| `recorded_at` | `TEXT` | 必填 | 登记时间 |

- 唯一组合　(scope_id, item_id, version_id)
- 唯一组合　(scope_id, item_id, revision_no)
- 唯一组合　(scope_id, item_id, label)
- (scope_id, item_id) → [items](#items) (scope_id, item_id)
- (scope_id, run_id) → [runs](#runs) (scope_id, run_id)

### version_links

从新版本指向来源或锁定的依赖。支持多父版本、局部修订和发布组合。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `child_id` | `TEXT` | PK2 | 新版本或发布组合 |
| `parent_id` | `TEXT` | PK3 | 来源或依赖版本 |
| `relation` | `TEXT` | PK4 | 父版本在当前变更中的用途 |
| `detail` | `TEXT` | 必填 | 依赖范围或变更原因 |

- (scope_id, child_id) → [versions](#versions) (scope_id, version_id)
- (scope_id, parent_id) → [versions](#versions) (scope_id, version_id)

### seals

封存版本及依赖集合，避免评审后偷换内容或删掉测试。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `version_id` | `TEXT` | PK2 | 已冻结版本 |
| `manifest_sha256` | `TEXT` | 必填 | 规范化版本及依赖清单的摘要 |
| `sealed_at` | `TEXT` | 必填 | 封存时间 |

- (scope_id, version_id) → [versions](#versions) (scope_id, version_id)

## 验收

### checks

对特定版本运行特定用例。旧消息中的通过声明只记 reported。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `check_no` | `INTEGER` | PK1 | 结果序号 |
| `scope_id` | `TEXT` | 必填 | 空间 |
| `subject_id` | `TEXT` | 必填 | 实测对象或组合 |
| `test_id` | `TEXT` | 必填 | 用例版本 |
| `run_id` | `TEXT` | 可空 | 实际测试执行 |
| `result` | `TEXT` | 必填 | 通过、失败、无法判断或仅有历史声明 |
| `report_id` | `TEXT` | 可空 | 已封存的检测报告 |
| `coverage` | `TEXT` | 必填 | 范围、计数、样本、阈值和工具版本摘要 |
| `checked_at` | `TEXT` | 必填 | 记录时间 |

- 唯一组合　(scope_id, check_no)
- (scope_id, subject_id) → [versions](#versions) (scope_id, version_id)
- (scope_id, test_id) → [versions](#versions) (scope_id, version_id)
- (scope_id, run_id) → [runs](#runs) (scope_id, run_id)
- (scope_id, report_id) → [seals](#seals) (scope_id, version_id)

### reviews

针对一个精确版本的独立裁决。撤回和纠正追加记录。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `review_no` | `INTEGER` | PK1 | 记录顺序 |
| `scope_id` | `TEXT` | 必填 | 空间 |
| `version_id` | `TEXT` | 必填 | 被审核的精确范围 |
| `lane` | `TEXT` | 必填 | 两条独立审核线 |
| `verdict` | `TEXT` | 必填 | 判定 |
| `reviewer_id` | `TEXT` | 必填 | 评审主体 |
| `prompt_id` | `TEXT` | 可空 | Owner 评语的原始消息 |
| `run_id` | `TEXT` | 可空 | Leader 实际审核轮次 |
| `allows_transfer` | `INTEGER` | 必填 / 默认 0 | 明示允许将该内容交换到另一空间 |
| `reason` | `TEXT` | 必填 | 依据、限制及进一步要求 |
| `recorded_at` | `TEXT` | 必填 | 记录时间 |

- 唯一组合　(scope_id, review_no)
- (scope_id, version_id) → [versions](#versions) (scope_id, version_id)
- (scope_id, reviewer_id) → [memberships](#memberships) (scope_id, actor_id)
- (scope_id, prompt_id) → [prompts](#prompts) (scope_id, prompt_id)
- (scope_id, reviewer_id, run_id) → [runs](#runs) (scope_id, employee_id, run_id)

### incidents

一次失败、漏检或返工。保留证据并区分执行与审核责任。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `incident_id` | `TEXT` | PK2 | 缺陷 ID |
| `version_id` | `TEXT` | 必填 | 出问题的版本 |
| `found_by_prompt` | `TEXT` | 可空 | 用户反馈 |
| `found_by_check` | `INTEGER` | 可空 | 机器或人工检查 |
| `escaped_review` | `INTEGER` | 可空 | 哪次审核没识别到，未知留空 |
| `evidence_ref` | `TEXT` | 必填 | 原始截图、时间点、报告或会话消息定位 |
| `symptom` | `TEXT` | 必填 | 可复查现象 |
| `diagnosis` | `TEXT` | 可空 | 原因分析，推测应注明 |
| `recorded_at` | `TEXT` | 必填 | 发现时间 |

- (scope_id, version_id) → [versions](#versions) (scope_id, version_id)
- (scope_id, found_by_prompt) → [prompts](#prompts) (scope_id, prompt_id)
- (scope_id, found_by_check) → [checks](#checks) (scope_id, check_no)
- (scope_id, escaped_review) → [reviews](#reviews) (scope_id, review_no)

### incident_actions

每个问题对应的修订、反例、回归用例、员工复训或经审核的豁免依据。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `incident_id` | `TEXT` | PK2 | 原问题 |
| `action` | `TEXT` | PK3 | 处置类型 |
| `version_id` | `TEXT` | PK4 | 具体产物或决策版本 |
| `rationale` | `TEXT` | 必填 | 为什么采取该行动 |

- (scope_id, incident_id) → [incidents](#incidents) (scope_id, incident_id)
- (scope_id, version_id) → [versions](#versions) (scope_id, version_id)

## 发布

### transfers

唯一允许跨空间的受限记录。公司下发固定副本，项目上提脱敏新版本。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `src_scope` | `TEXT` | 必填 | 来源空间 |
| `src_version` | `TEXT` | 必填 | 来源版本 |
| `dst_scope` | `TEXT` | PK1 | 目标空间 |
| `dst_version` | `TEXT` | PK2 | 目标独立版本 |
| `mode` | `TEXT` | 必填 | 向项目采用或向公司提炼 |
| `source_review` | `INTEGER` | 必填 | 源 Owner 对本次共享范围的明确授权 |
| `justification` | `TEXT` | 必填 | 采用理由或脱敏检查记录 |
| `transferred_at` | `TEXT` | 必填 | 交换时间 |

- (src_scope, src_version) → [seals](#seals) (scope_id, version_id)
- (dst_scope, dst_version) → [versions](#versions) (scope_id, version_id)
- (src_scope, source_review) → [reviews](#reviews) (scope_id, review_no)

### publications

每个组合的生产指针事件。允许明确回滚和停用，禁止自动兜底。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `pub_no` | `INTEGER` | PK1 | 生产指针事件序号 |
| `scope_id` | `TEXT` | 必填 | 空间 |
| `item_id` | `TEXT` | 必填 | 精确发布组合键 |
| `version_id` | `TEXT` | 必填 | 组合版本 |
| `action` | `TEXT` | 必填 | 发布、显式回退或停用 |
| `prompt_id` | `TEXT` | 必填 | 决策来源 |
| `reason` | `TEXT` | 必填 | 生效或撤销理由 |
| `recorded_at` | `TEXT` | 必填 | 生效时间 |

- (scope_id, item_id, version_id) → [versions](#versions) (scope_id, item_id, version_id)
- (scope_id, prompt_id) → [prompts](#prompts) (scope_id, prompt_id)

### deliveries

实际发给 Owner 的版本。展示候选不改变生产基准。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `delivery_id` | `TEXT` | PK2 | 交付批次 ID |
| `task_id` | `TEXT` | 必填 | 交付任务 |
| `run_id` | `TEXT` | 必填 | 发出或整理交付的执行 |
| `reply_id` | `TEXT` | 必填 | 最终答复的固定版本 |
| `purpose` | `TEXT` | 必填 | 待审、正式交付或咨询 |
| `delivered_at` | `TEXT` | 必填 | 实际交付时间 |

- (scope_id, task_id, run_id) → [runs](#runs) (scope_id, task_id, run_id)
- (scope_id, reply_id) → [versions](#versions) (scope_id, version_id)

### delivery_items

交付内容逐项列出，可重建当时的文件、演示及报告集合。

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `TEXT` | PK1 | 空间 |
| `delivery_id` | `TEXT` | PK2 | 交付批次 |
| `version_id` | `TEXT` | PK3 | 实际收到的版本 |
| `purpose` | `TEXT` | 必填 | 在交付中的用途 |

- (scope_id, delivery_id) → [deliveries](#deliveries) (scope_id, delivery_id)
- (scope_id, version_id) → [versions](#versions) (scope_id, version_id)

## Lance

### lance_catalog

每个成果版本一行。可搜索历史，实际加载前回查生产指针。

来源　items, versions, seals, runs, reviews, current_checks, production_catalog, version_links

可见范围　已授权项目成员，排除受限原文及员工机密

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `utf8` | 键 | 空间，与授权过滤条件严格匹配 |
| `source_watermark` | `int64` | 必填 | 构建所用的事件序号上界 |
| `generation` | `utf8` | 必填 | 同批快照标识 |
| `acl` | `utf8` | 必填 | 索引访问级别 |
| `version_id` | `utf8` | 键 | 版本主键 |
| `item_id` | `utf8` | 必填 | 逻辑对象 |
| `item_key` | `utf8` | 必填 | 精确匹配键 |
| `kind` | `utf8` | 必填 | 成果类型 |
| `label` | `utf8` | 必填 | 本对象显示版本 |
| `revision_no` | `int64` | 可空 | 对象内版本顺序，历史顺序未知时不参与最新版本选择 |
| `summary` | `utf8` | 必填 | 对项目成员可见的描述 |
| `facets_json` | `utf8` | 必填 | 使用范围与标签 |
| `uri` | `utf8` | 可空 | 受控文件定位符 |
| `sha256` | `utf8` | 可空 | 内容摘要 |
| `run_id` | `utf8` | 可空 | 生产执行 |
| `session_id` | `utf8` | 可空 | 主触发会话 |
| `session_label` | `utf8` | 可空 | 授权可见的会话名 |
| `leader_status` | `utf8` | 必填 | Leader 审核 |
| `owner_status` | `utf8` | 必填 | Owner 审核 |
| `tech_status` | `utf8` | 必填 | 通过、失败、阻塞、缺证或不适用 |
| `live` | `bool` | 必填 | 是否是当前有效组合 |
| `skill_refs` | `list<utf8>` | 必填 | 锁定的 Skill 版本与固定路径组成的 JSON 字符串列表 |
| `test_ids` | `list<utf8>` | 必填 | 适用用例版本 |
| `component_ids` | `list<utf8>` | 必填 | 组合成员版本 |

### lance_lineage

可导航的血缘边。正反向追查，由经过外键约束的业务记录推导。

来源　task_prompts, prompt_links, prompt_refs, runs, run_inputs, versions, version_links, checks, reviews, incidents, incident_actions, handoffs, deliveries, delivery_items

可见范围　项目内授权可见的端点交集，不投影跨项目交换边

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `utf8` | 键 | 空间，与授权过滤条件严格匹配 |
| `source_watermark` | `int64` | 必填 | 构建所用的事件序号上界 |
| `generation` | `utf8` | 必填 | 同批快照标识 |
| `acl` | `utf8` | 必填 | 索引访问级别 |
| `edge_id` | `utf8` | 键 | 来源表、复合键和边类型稳定编码 |
| `from_kind` | `utf8` | 必填 | 起点类型 |
| `from_id` | `utf8` | 必填 | 起点 ID |
| `relation` | `utf8` | 必填 | 有向边语义 |
| `to_kind` | `utf8` | 必填 | 终点类型 |
| `to_id` | `utf8` | 必填 | 终点 ID |
| `source_key` | `utf8` | 必填 | 权威记录的复合键 |
| `basis` | `utf8` | 必填 | 明确、推断、历史自报或复核 |
| `reason` | `utf8` | 可空 | 可分享的变更原因 |

### lance_employee

每次任用或配置变化一行。最新状态与历次表现分开保留。

来源　actors, employee_events, runs, handoffs, reviews, incidents, checks

可见范围　本空间 Owner 与负责该岗位的 Leader，仅允许匿名汇总上提

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `utf8` | 键 | 空间，与授权过滤条件严格匹配 |
| `source_watermark` | `int64` | 必填 | 构建所用的事件序号上界 |
| `generation` | `utf8` | 必填 | 同批快照标识 |
| `acl` | `utf8` | 必填 | 索引访问级别 |
| `event_no` | `int64` | 键 | 任用事件序号 |
| `employee_id` | `utf8` | 必填 | 稳定员工 ID |
| `profile_id` | `utf8` | 可空 | 岗位版本 |
| `state` | `utf8` | 必填 | 任用状态 |
| `is_current` | `bool` | 必填 | 空间内最新事件 |
| `reason` | `utf8` | 必填 | 任用依据摘要 |
| `run_count` | `int64` | 必填 | 该配置快照的执行样本数 |
| `proven_skills` | `list<utf8>` | 必填 | 有验收记录的技能版本 |
| `incident_ids` | `list<utf8>` | 必填 | 带依据的关联问题，执行与漏审分列查看 |
| `case_ref` | `utf8` | 可空 | 受限档案入口 |

### lance_prompt_effects

每个项目输入一行。无后续结果的咨询也保留，所有列表允许为空。

来源　sessions, prompts, task_prompts, runs, prompt_refs, reviews, versions, deliveries, delivery_items

可见范围　Owner 私有复盘空间，按 Owner 单独分区

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `utf8` | 键 | 空间，与授权过滤条件严格匹配 |
| `source_watermark` | `int64` | 必填 | 构建所用的事件序号上界 |
| `generation` | `utf8` | 必填 | 同批快照标识 |
| `acl` | `utf8` | 必填 | 索引访问级别 |
| `prompt_id` | `utf8` | 键 | 消息 ID |
| `owner_id` | `utf8` | 必填 | 提交人 |
| `session_id` | `utf8` | 必填 | 会话 ID |
| `session_label` | `utf8` | 必填 | 原会话名 |
| `seq` | `int64` | 必填 | 会话内顺序 |
| `sent_at` | `timestamp[us,UTC]` | 可空 | 原始时间 |
| `anchor` | `utf8` | 必填 | 私有 prompts.md 中的稳定锚点 |
| `intents` | `list<utf8>` | 必填 | 意图集合 |
| `task_ids` | `list<utf8>` | 必填 | 任务集合 |
| `milestone_ids` | `list<utf8>` | 必填 | 里程碑集合 |
| `run_ids` | `list<utf8>` | 必填 | 直接触发的执行 |
| `output_ids` | `list<utf8>` | 必填 | 直接产生的成果版本 |
| `review_ids` | `list<int64>` | 必填 | 引起的裁决 |
| `delivery_ids` | `list<utf8>` | 必填 | 触发的实际交付批次 |

### lance_lessons

每个经验片段一行，包括适用场景、正反例与可复用测试。

来源　incidents, incident_actions, versions, checks, reviews

可见范围　新员工仅可见授权范围内已脱敏的案例

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `utf8` | 键 | 空间，与授权过滤条件严格匹配 |
| `source_watermark` | `int64` | 必填 | 构建所用的事件序号上界 |
| `generation` | `utf8` | 必填 | 同批快照标识 |
| `acl` | `utf8` | 必填 | 索引访问级别 |
| `lesson_id` | `utf8` | 键 | 片段标识 |
| `incident_id` | `utf8` | 可空 | 本空间缺陷来源 |
| `module` | `utf8` | 必填 | 模块 |
| `symptom` | `utf8` | 必填 | 可观察症状 |
| `remedy` | `utf8` | 必填 | 复现与修复方法 |
| `skill_ids` | `list<utf8>` | 必填 | 适用 Skill 版本 |
| `test_ids` | `list<utf8>` | 必填 | 回归测试版本 |
| `counterexamples` | `list<utf8>` | 必填 | 失败样本版本 |
| `evidence_id` | `utf8` | 可空 | 可复核证据版本 |

### lance_embeddings

可选的语义索引。模型和维度写入分区清单，示例维度 768，首版可不生成。

来源　catalog, lessons

可见范围　继承来源访问控制，禁用原始 Prompt 与员工私密材料

| 字段 | 类型 | 约束 | 语义 |
|---|---|---|---|
| `scope_id` | `utf8` | 键 | 空间，与授权过滤条件严格匹配 |
| `source_watermark` | `int64` | 必填 | 构建所用的事件序号上界 |
| `generation` | `utf8` | 必填 | 同批快照标识 |
| `acl` | `utf8` | 必填 | 索引访问级别 |
| `kind` | `utf8` | 键 | catalog 或 lessons |
| `row_key` | `utf8` | 键 | 来源行键 |
| `model_ref` | `utf8` | 键 | 模型、维度和预处理版本 |
| `source_hash` | `utf8` | 必填 | 参与编码的内容摘要 |
| `vector` | `fixed_size_list<float32,768>` | 必填 | 同一模型下的特征向量 |

## SQL 视图

- **current_reviews**　每件成果两条审批线各自最后一次裁决。
- **current_checks**　每个对象和用例的最近实测，排除 reported。
- **current_employees**　按员工和空间取得最近一次任用。
- **version_info**　将逻辑对象的类型、键和标题补入具体版本。
- **local_pass**　已封存、双方批准、无阻塞且所声明用例已通过。没有声明用例的普通对象仍可审核。
- **approved_units**　排除组合，另检查采用的公司来源仍有授权。
- **eligible_bundles**　所有成员有效、至少有产物、Skill、测试各一项的组合。
- **current_publications**　每个发布键的最后一次指针事件，保留停用状态。
- **production_catalog**　当前已发布、仍有资格、未停用的精确版本。
