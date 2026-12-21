-- Agent Company • RFC 0001 • SQLite 3.40+ • 在空库执行。每个连接必须单独设置外键检查。
PRAGMA foreign_keys = ON;
BEGIN;

-- @ 边界 | scopes | 一家公司及其项目，每个空间拥有独立的命名和权限范围。
CREATE TABLE scopes (
  scope_id TEXT PRIMARY KEY, -- 空间标识。公司固定为 org，项目使用稳定 ID
  kind TEXT NOT NULL CHECK(kind IN ('company','project')), -- 空间类型
  slug TEXT NOT NULL UNIQUE, -- 供命令行使用的短名
  title TEXT NOT NULL, -- 显示名称
  repo_uri TEXT NOT NULL UNIQUE, -- 不带凭据的仓库标识
  CHECK((kind='company')=(scope_id='org'))
) STRICT;

-- @ 边界 | actors | 人与 Agent 的公司身份。名称允许改变，ID 永不复用。
CREATE TABLE actors (
  actor_id TEXT PRIMARY KEY, -- 公司范围内的稳定 ID
  kind TEXT NOT NULL CHECK(kind IN ('owner','employee')), -- 人类项目负责人或 Agent 员工
  display_name TEXT NOT NULL, -- 当前显示名
  created_at TEXT NOT NULL -- 身份创建时间
) STRICT;

-- @ 边界 | memberships | 哪些身份能进入哪些空间。退出只标记失效，历史记录继续有效。
CREATE TABLE memberships (
  scope_id TEXT NOT NULL, -- 授权空间
  actor_id TEXT NOT NULL, -- 被授权主体
  access TEXT NOT NULL CHECK(access IN ('owner','leader','worker','reader')), -- 当前权限级别
  active INTEGER NOT NULL DEFAULT 1 CHECK(active IN (0,1)), -- 当前授权是否生效
  PRIMARY KEY(scope_id,actor_id),
  FOREIGN KEY(scope_id) REFERENCES scopes,
  FOREIGN KEY(actor_id) REFERENCES actors
) STRICT;

-- @ 需求 | sessions | 对话容器。一次会话可以跨里程碑，标题不能用作身份。
CREATE TABLE sessions (
  scope_id TEXT NOT NULL, -- 所属空间
  session_id TEXT NOT NULL, -- 归一化的会话 ID
  source TEXT NOT NULL, -- 来源系统与实例
  external_id TEXT NOT NULL, -- 来源会话 ID
  title TEXT NOT NULL, -- 最近一次同步的会话名
  start_reason TEXT, -- 开始目的，未知可空
  end_reason TEXT, -- 结束或中断原因，未知可空
  started_at TEXT, -- 来源开始时间
  ended_at TEXT, -- 结束时间。未知或未结束时为空
  state TEXT NOT NULL CHECK(state IN ('open','closed','interrupted','unknown')), -- 会话状态
  PRIMARY KEY(scope_id,session_id),
  UNIQUE(scope_id,source,external_id),
  FOREIGN KEY(scope_id) REFERENCES scopes
) STRICT;

-- @ 需求 | prompts | 一条 Owner 输入只入账一次。原话通过受限内容引用访问。
CREATE TABLE prompts (
  scope_id TEXT NOT NULL, -- 空间
  prompt_id TEXT NOT NULL, -- 内部消息 ID
  session_id TEXT NOT NULL, -- 所属会话
  source_msg_id TEXT NOT NULL, -- 来源消息或编辑修订 ID
  seq INTEGER NOT NULL CHECK(seq>0), -- 来源会话内稳定顺序
  owner_id TEXT NOT NULL, -- 作者 ID
  author_label TEXT NOT NULL, -- 当时显示名
  session_label TEXT NOT NULL, -- 当时会话名
  body_ref TEXT NOT NULL, -- 私有原文或可核实的脱敏副本定位符
  body_sha256 TEXT NOT NULL CHECK(length(body_sha256)=64), -- 对应保存内容的摘要
  sent_at TEXT, -- 原始发送时间，未知不可用导入时间冒充
  captured_at TEXT NOT NULL, -- 采集时间
  sensitivity TEXT NOT NULL CHECK(sensitivity IN ('private','restricted','redacted')), -- 读取和导出级别
  PRIMARY KEY(scope_id,prompt_id),
  UNIQUE(scope_id,session_id,source_msg_id),
  UNIQUE(scope_id,session_id,seq),
  FOREIGN KEY(scope_id,session_id) REFERENCES sessions,
  FOREIGN KEY(scope_id,owner_id) REFERENCES memberships
) STRICT;

-- @ 需求 | prompt_links | 跨消息语义关系，包括跨会话纠正。时间相邻不自动代表因果。
CREATE TABLE prompt_links (
  scope_id TEXT NOT NULL, -- 空间
  from_prompt TEXT NOT NULL, -- 后来的消息
  to_prompt TEXT NOT NULL, -- 关联的原消息
  relation TEXT NOT NULL CHECK(relation IN ('continues','corrects','supersedes','answers','clarifies')), -- 消息关系
  basis TEXT NOT NULL CHECK(basis IN ('explicit','inferred','confirmed')), -- 直接引用、推断或确认
  PRIMARY KEY(scope_id,from_prompt,to_prompt,relation),
  CHECK(from_prompt<>to_prompt),
  FOREIGN KEY(scope_id,from_prompt) REFERENCES prompts,
  FOREIGN KEY(scope_id,to_prompt) REFERENCES prompts
) STRICT;

-- @ 需求 | milestones | 一次可复盘的交付目标，允许跨会话。
CREATE TABLE milestones (
  scope_id TEXT NOT NULL, -- 空间
  milestone_id TEXT NOT NULL, -- 里程碑 ID
  title TEXT NOT NULL, -- 名称
  outcome TEXT NOT NULL, -- 验收目标与成功口径
  opened_by TEXT NOT NULL, -- 发起消息
  opened_at TEXT NOT NULL, -- 开始时间
  closed_at TEXT, -- 关闭时间
  close_reason TEXT, -- 完成、撤销或被替代的依据
  PRIMARY KEY(scope_id,milestone_id),
  FOREIGN KEY(scope_id,opened_by) REFERENCES prompts,
  CHECK(closed_at IS NULL OR close_reason IS NOT NULL)
) STRICT;

-- @ 需求 | tasks | 可独立验收的一次工作。变更需求用后续消息或新任务追踪。
CREATE TABLE tasks (
  scope_id TEXT NOT NULL, -- 空间
  task_id TEXT NOT NULL, -- 任务 ID
  milestone_id TEXT, -- 所属里程碑，咨询可为空
  parent_task_id TEXT, -- 上层任务
  module TEXT NOT NULL, -- 模块短名
  goal TEXT NOT NULL, -- 要实现的结果
  acceptance TEXT NOT NULL, -- 可观察的验收标准
  protected_scope TEXT NOT NULL, -- 不允许改变的内容
  state TEXT NOT NULL CHECK(state IN ('planned','active','blocked','review','done','cancelled')), -- 当前状态
  PRIMARY KEY(scope_id,task_id),
  CHECK(parent_task_id IS NULL OR parent_task_id<>task_id),
  FOREIGN KEY(scope_id) REFERENCES scopes,
  FOREIGN KEY(scope_id,milestone_id) REFERENCES milestones,
  FOREIGN KEY(scope_id,parent_task_id) REFERENCES tasks
) STRICT;

-- @ 需求 | task_prompts | 多对多。一条消息可同时批准旧成果、发起新工作和追问交付。
CREATE TABLE task_prompts (
  scope_id TEXT NOT NULL, -- 空间
  task_id TEXT NOT NULL, -- 被影响任务
  prompt_id TEXT NOT NULL, -- 关联输入
  intent TEXT NOT NULL CHECK(intent IN ('request','clarify','correct','approve','reject','follow_up','explore','redirect')), -- 对该任务的具体意图
  PRIMARY KEY(scope_id,task_id,prompt_id,intent),
  FOREIGN KEY(scope_id,task_id) REFERENCES tasks,
  FOREIGN KEY(scope_id,prompt_id) REFERENCES prompts
) STRICT;

-- @ 成果 | items | 逻辑对象。美术、功能、技能、用例和岗位使用同一套版本机制。
CREATE TABLE items (
  scope_id TEXT NOT NULL, -- 空间
  item_id TEXT NOT NULL, -- 对象 ID，跨版本不变
  kind TEXT NOT NULL CHECK(kind IN ('art','animation','audio','feature','code','spec','policy','decision','skill','test','profile','playbook','report','reply','bundle','reference')), -- 对象类型
  item_key TEXT NOT NULL, -- 稳定的精确查询键，包含模块和适用范围
  title TEXT NOT NULL, -- 人可读标题
  PRIMARY KEY(scope_id,item_id),
  UNIQUE(scope_id,item_key),
  FOREIGN KEY(scope_id) REFERENCES scopes
) STRICT;

-- @ 成果 | versions | 不可变修订。一个文件或一份完整清单加内容摘要。允许只有来源、暂未取回原件的历史记录。
CREATE TABLE versions (
  scope_id TEXT NOT NULL, -- 空间
  version_id TEXT NOT NULL, -- 稳定版本 ID
  item_id TEXT NOT NULL, -- 所属逻辑对象
  label TEXT NOT NULL, -- 展示版本号，仅在对象内唯一
  revision_no INTEGER CHECK(revision_no>0), -- 同一对象内的版本顺序，历史顺序未知时留空
  origin TEXT NOT NULL CHECK(origin IN ('run','historical','seed','adopt','promote')), -- 生成、历史导入、初始化、采用或上提
  run_id TEXT, -- 生成该版本的执行记录，未知不编造
  source_ref TEXT NOT NULL, -- 来源消息、提交、运行或受限交换凭据
  uri TEXT, -- 固定到提交或内容地址的文件或清单
  sha256 TEXT CHECK(sha256 IS NULL OR length(sha256)=64), -- 对实际文件或清单计算的内容摘要
  facets TEXT NOT NULL DEFAULT '{}' CHECK(json_valid(facets) AND json_type(facets)='object'), -- 本版本的品种、年龄、动作或适用条件等
  summary TEXT NOT NULL, -- 改动和理由
  recorded_at TEXT NOT NULL, -- 登记时间
  PRIMARY KEY(scope_id,version_id),
  UNIQUE(scope_id,item_id,label),
  UNIQUE(scope_id,item_id,revision_no),
  CHECK(origin='historical' OR revision_no IS NOT NULL),
  UNIQUE(scope_id,item_id,version_id),
  CHECK((origin='run')=(run_id IS NOT NULL)),
  CHECK((uri IS NULL)=(sha256 IS NULL)),
  CHECK(origin='historical' OR uri IS NOT NULL),
  FOREIGN KEY(scope_id,item_id) REFERENCES items,
  FOREIGN KEY(scope_id,run_id) REFERENCES runs
) STRICT;

-- @ 成果 | version_links | 从新版本指向来源或锁定的依赖。支持多父版本、局部修订和发布组合。
CREATE TABLE version_links (
  scope_id TEXT NOT NULL, -- 空间
  child_id TEXT NOT NULL, -- 新版本或发布组合
  parent_id TEXT NOT NULL, -- 来源或依赖版本
  relation TEXT NOT NULL CHECK(relation IN ('derived_from','fixes','implements','learned_from','baseline','component','skill','required_test','protects','evidence')), -- 父版本在当前变更中的用途
  detail TEXT NOT NULL, -- 依赖范围或变更原因
  PRIMARY KEY(scope_id,child_id,parent_id,relation),
  CHECK(child_id<>parent_id),
  FOREIGN KEY(scope_id,child_id) REFERENCES versions,
  FOREIGN KEY(scope_id,parent_id) REFERENCES versions
) STRICT;

-- @ 成果 | seals | 封存版本及依赖集合，避免评审后偷换内容或删掉测试。
CREATE TABLE seals (
  scope_id TEXT NOT NULL, -- 空间
  version_id TEXT NOT NULL, -- 已冻结版本
  manifest_sha256 TEXT NOT NULL CHECK(length(manifest_sha256)=64), -- 规范化版本及依赖清单的摘要
  sealed_at TEXT NOT NULL, -- 封存时间
  PRIMARY KEY(scope_id,version_id),
  FOREIGN KEY(scope_id,version_id) REFERENCES versions
) STRICT;

-- @ 执行 | employee_events | 公司任用与项目岗位历史，追加事件。换配置、离任、停用和恢复都保留理由。
CREATE TABLE employee_events (
  event_no INTEGER PRIMARY KEY AUTOINCREMENT, -- 决策记录序号
  scope_id TEXT NOT NULL, -- 公司或项目
  employee_id TEXT NOT NULL, -- 员工身份
  state TEXT NOT NULL CHECK(state IN ('active','suspended','terminated','retired')), -- 本空间的任用状态
  profile_id TEXT, -- 角色、职责、模型偏好和交接要求的配置版本
  decided_by TEXT NOT NULL, -- 作出决策的成员
  reason TEXT NOT NULL, -- 事实与可观察理由
  evidence_id TEXT, -- 关联复核证据
  prompt_id TEXT, -- 触发决策的 Owner 消息，初始化可空
  recorded_at TEXT NOT NULL, -- 变更时间
  UNIQUE(scope_id,employee_id,event_no),
  CHECK(state<>'active' OR profile_id IS NOT NULL),
  CHECK(state<>'terminated' OR evidence_id IS NOT NULL),
  FOREIGN KEY(scope_id,employee_id) REFERENCES memberships,
  FOREIGN KEY(scope_id,profile_id) REFERENCES seals,
  FOREIGN KEY(scope_id,decided_by) REFERENCES memberships,
  FOREIGN KEY(scope_id,evidence_id) REFERENCES versions,
  FOREIGN KEY(scope_id,prompt_id) REFERENCES prompts
) STRICT;

-- @ 执行 | runs | 一次 Agent 执行或一轮复核。重试生成新的 run，锁定当时岗位和环境。
CREATE TABLE runs (
  scope_id TEXT NOT NULL, -- 空间
  run_id TEXT NOT NULL, -- 执行 ID
  task_id TEXT NOT NULL, -- 所属任务
  trigger_id TEXT NOT NULL, -- 可追溯的 Owner 根输入
  trigger_intent TEXT NOT NULL, -- 触发本轮的具体意图
  employee_id TEXT NOT NULL, -- 执行者
  employee_event INTEGER NOT NULL, -- 执行时的任用快照
  parent_run TEXT, -- 调度本次工作的父执行
  purpose TEXT NOT NULL CHECK(purpose IN ('plan','build','test','review','handoff','replay','answer')), -- 本轮职责
  model_ref TEXT NOT NULL, -- 实际模型和配置标识
  harness_ref TEXT NOT NULL, -- 工具、提示模板和运行环境的固定清单
  started_at TEXT NOT NULL, -- 开始时间
  ended_at TEXT, -- 结束时间
  state TEXT NOT NULL CHECK(state IN ('running','succeeded','failed','cancelled','interrupted')), -- 执行状态
  tokens INTEGER CHECK(tokens IS NULL OR tokens>=0), -- 可用时记录消耗，未知留空
  outcome TEXT, -- 结果或中止原因
  PRIMARY KEY(scope_id,run_id),
  UNIQUE(scope_id,task_id,run_id),
  UNIQUE(scope_id,employee_id,run_id),
  CHECK(parent_run IS NULL OR parent_run<>run_id),
  CHECK((state='running')=(ended_at IS NULL)),
  FOREIGN KEY(scope_id,task_id,trigger_id,trigger_intent) REFERENCES task_prompts,
  FOREIGN KEY(scope_id,employee_id,employee_event) REFERENCES employee_events(scope_id,employee_id,event_no),
  FOREIGN KEY(scope_id,parent_run) REFERENCES runs
) STRICT;

-- @ 执行 | run_inputs | 实际使用的版本清单。区分已批准的生产输入、候选和缺陷反例。
CREATE TABLE run_inputs (
  scope_id TEXT NOT NULL, -- 空间
  run_id TEXT NOT NULL, -- 消费该输入的执行
  version_id TEXT NOT NULL, -- 精确输入版本
  usage TEXT NOT NULL CHECK(usage IN ('baseline','skill','test','context','counterexample','candidate','bundle')), -- 使用目的
  PRIMARY KEY(scope_id,run_id,version_id,usage),
  FOREIGN KEY(scope_id,run_id) REFERENCES runs,
  FOREIGN KEY(scope_id,version_id) REFERENCES versions
) STRICT;

-- @ 执行 | handoffs | 委派、复核和退回的通信依据。
CREATE TABLE handoffs (
  scope_id TEXT NOT NULL, -- 空间
  handoff_id TEXT NOT NULL, -- 交接 ID
  sender_run TEXT NOT NULL, -- 发起执行
  receiver_run TEXT NOT NULL, -- 接手执行
  instruction_ref TEXT NOT NULL, -- 交接原文或受限定位符
  contract TEXT NOT NULL, -- 预期产物、禁止修改项与验收口径
  recorded_at TEXT NOT NULL, -- 交接时间
  PRIMARY KEY(scope_id,handoff_id),
  CHECK(sender_run<>receiver_run),
  FOREIGN KEY(scope_id,sender_run) REFERENCES runs,
  FOREIGN KEY(scope_id,receiver_run) REFERENCES runs
) STRICT;

-- @ 验收 | checks | 对特定版本运行特定用例。旧消息中的通过声明只记 reported。
CREATE TABLE checks (
  check_no INTEGER PRIMARY KEY AUTOINCREMENT, -- 结果序号
  scope_id TEXT NOT NULL, -- 空间
  subject_id TEXT NOT NULL, -- 实测对象或组合
  test_id TEXT NOT NULL, -- 用例版本
  run_id TEXT, -- 实际测试执行
  result TEXT NOT NULL CHECK(result IN ('pass','fail','blocked','reported')), -- 通过、失败、无法判断或仅有历史声明
  report_id TEXT, -- 已封存的检测报告
  coverage TEXT NOT NULL, -- 范围、计数、样本、阈值和工具版本摘要
  checked_at TEXT NOT NULL, -- 记录时间
  UNIQUE(scope_id,check_no),
  CHECK(result='reported' OR (run_id IS NOT NULL AND report_id IS NOT NULL)),
  FOREIGN KEY(scope_id,subject_id) REFERENCES versions,
  FOREIGN KEY(scope_id,test_id) REFERENCES versions,
  FOREIGN KEY(scope_id,run_id) REFERENCES runs,
  FOREIGN KEY(scope_id,report_id) REFERENCES seals
) STRICT;

-- @ 验收 | reviews | 针对一个精确版本的独立裁决。撤回和纠正追加记录。
CREATE TABLE reviews (
  review_no INTEGER PRIMARY KEY AUTOINCREMENT, -- 记录顺序
  scope_id TEXT NOT NULL, -- 空间
  version_id TEXT NOT NULL, -- 被审核的精确范围
  lane TEXT NOT NULL CHECK(lane IN ('owner','leader')), -- 两条独立审核线
  verdict TEXT NOT NULL CHECK(verdict IN ('approve','revise','reject','withdraw')), -- 判定
  reviewer_id TEXT NOT NULL, -- 评审主体
  prompt_id TEXT, -- Owner 评语的原始消息
  run_id TEXT, -- Leader 实际审核轮次
  allows_transfer INTEGER NOT NULL DEFAULT 0 CHECK(allows_transfer IN (0,1)), -- 明示允许将该内容交换到另一空间
  reason TEXT NOT NULL, -- 依据、限制及进一步要求
  recorded_at TEXT NOT NULL, -- 记录时间
  UNIQUE(scope_id,review_no),
  CHECK((lane='owner' AND prompt_id IS NOT NULL AND run_id IS NULL)
     OR (lane='leader' AND run_id IS NOT NULL AND prompt_id IS NULL)),
  CHECK(allows_transfer=0 OR (lane='owner' AND verdict='approve')),
  FOREIGN KEY(scope_id,version_id) REFERENCES versions,
  FOREIGN KEY(scope_id,reviewer_id) REFERENCES memberships,
  FOREIGN KEY(scope_id,prompt_id) REFERENCES prompts,
  FOREIGN KEY(scope_id,reviewer_id,run_id) REFERENCES runs(scope_id,employee_id,run_id)
) STRICT;

-- @ 验收 | incidents | 一次失败、漏检或返工。保留证据并区分执行与审核责任。
CREATE TABLE incidents (
  scope_id TEXT NOT NULL, -- 空间
  incident_id TEXT NOT NULL, -- 缺陷 ID
  version_id TEXT NOT NULL, -- 出问题的版本
  found_by_prompt TEXT, -- 用户反馈
  found_by_check INTEGER, -- 机器或人工检查
  escaped_review INTEGER, -- 哪次审核没识别到，未知留空
  evidence_ref TEXT NOT NULL, -- 原始截图、时间点、报告或会话消息定位
  symptom TEXT NOT NULL, -- 可复查现象
  diagnosis TEXT, -- 原因分析，推测应注明
  recorded_at TEXT NOT NULL, -- 发现时间
  PRIMARY KEY(scope_id,incident_id),
  CHECK(found_by_prompt IS NOT NULL OR found_by_check IS NOT NULL),
  FOREIGN KEY(scope_id,version_id) REFERENCES versions,
  FOREIGN KEY(scope_id,found_by_prompt) REFERENCES prompts,
  FOREIGN KEY(scope_id,found_by_check) REFERENCES checks(scope_id,check_no),
  FOREIGN KEY(scope_id,escaped_review) REFERENCES reviews(scope_id,review_no)
) STRICT;

-- @ 验收 | incident_actions | 每个问题对应的修订、反例、回归用例、员工复训或经审核的豁免依据。
CREATE TABLE incident_actions (
  scope_id TEXT NOT NULL, -- 空间
  incident_id TEXT NOT NULL, -- 原问题
  action TEXT NOT NULL CHECK(action IN ('fix','test','skill','counterexample','profile','waiver','verified')), -- 处置类型
  version_id TEXT NOT NULL, -- 具体产物或决策版本
  rationale TEXT NOT NULL, -- 为什么采取该行动
  PRIMARY KEY(scope_id,incident_id,action,version_id),
  FOREIGN KEY(scope_id,incident_id) REFERENCES incidents,
  FOREIGN KEY(scope_id,version_id) REFERENCES versions
) STRICT;

-- @ 发布 | transfers | 唯一允许跨空间的受限记录。公司下发固定副本，项目上提脱敏新版本。
CREATE TABLE transfers (
  src_scope TEXT NOT NULL, -- 来源空间
  src_version TEXT NOT NULL, -- 来源版本
  dst_scope TEXT NOT NULL, -- 目标空间
  dst_version TEXT NOT NULL, -- 目标独立版本
  mode TEXT NOT NULL CHECK(mode IN ('adopt','promote')), -- 向项目采用或向公司提炼
  source_review INTEGER NOT NULL, -- 源 Owner 对本次共享范围的明确授权
  justification TEXT NOT NULL, -- 采用理由或脱敏检查记录
  transferred_at TEXT NOT NULL, -- 交换时间
  PRIMARY KEY(dst_scope,dst_version),
  CHECK((mode='adopt' AND src_scope='org' AND dst_scope<>'org')
     OR (mode='promote' AND dst_scope='org' AND src_scope<>'org')),
  FOREIGN KEY(src_scope,src_version) REFERENCES seals,
  FOREIGN KEY(dst_scope,dst_version) REFERENCES versions,
  FOREIGN KEY(src_scope,source_review) REFERENCES reviews(scope_id,review_no)
) STRICT;

-- @ 发布 | publications | 每个组合的生产指针事件。允许明确回滚和停用，禁止自动兜底。
CREATE TABLE publications (
  pub_no INTEGER PRIMARY KEY AUTOINCREMENT, -- 生产指针事件序号
  scope_id TEXT NOT NULL, -- 空间
  item_id TEXT NOT NULL, -- 精确发布组合键
  version_id TEXT NOT NULL, -- 组合版本
  action TEXT NOT NULL CHECK(action IN ('publish','rollback','disable')), -- 发布、显式回退或停用
  prompt_id TEXT NOT NULL, -- 决策来源
  reason TEXT NOT NULL, -- 生效或撤销理由
  recorded_at TEXT NOT NULL, -- 生效时间
  FOREIGN KEY(scope_id,item_id,version_id) REFERENCES versions(scope_id,item_id,version_id),
  FOREIGN KEY(scope_id,prompt_id) REFERENCES prompts
) STRICT;

-- @ 发布 | deliveries | 实际发给 Owner 的版本。展示候选不改变生产基准。
CREATE TABLE deliveries (
  scope_id TEXT NOT NULL, -- 空间
  delivery_id TEXT NOT NULL, -- 交付批次 ID
  task_id TEXT NOT NULL, -- 交付任务
  run_id TEXT NOT NULL, -- 发出或整理交付的执行
  reply_id TEXT NOT NULL, -- 最终答复的固定版本
  purpose TEXT NOT NULL CHECK(purpose IN ('preview','final','answer')), -- 待审、正式交付或咨询
  delivered_at TEXT NOT NULL, -- 实际交付时间
  PRIMARY KEY(scope_id,delivery_id),
  FOREIGN KEY(scope_id,task_id,run_id) REFERENCES runs(scope_id,task_id,run_id),
  FOREIGN KEY(scope_id,reply_id) REFERENCES versions
) STRICT;

-- @ 发布 | delivery_items | 交付内容逐项列出，可重建当时的文件、演示及报告集合。
CREATE TABLE delivery_items (
  scope_id TEXT NOT NULL, -- 空间
  delivery_id TEXT NOT NULL, -- 交付批次
  version_id TEXT NOT NULL, -- 实际收到的版本
  purpose TEXT NOT NULL, -- 在交付中的用途
  PRIMARY KEY(scope_id,delivery_id,version_id),
  FOREIGN KEY(scope_id,delivery_id) REFERENCES deliveries,
  FOREIGN KEY(scope_id,version_id) REFERENCES versions
) STRICT;

-- @ 需求 | prompt_refs | 消息直接引用的版本或历史回复，缺失执行细节时仍能保留可核实的来源。
CREATE TABLE prompt_refs (
  scope_id TEXT NOT NULL, -- 空间
  prompt_id TEXT NOT NULL, -- Owner 消息
  version_id TEXT NOT NULL, -- 附件、提及的对象或回复
  relation TEXT NOT NULL CHECK(relation IN ('attached','mentions','reported_result','feedback','reply')), -- 关系类型，不能替代正式审核
  source_ref TEXT NOT NULL, -- 原始出处
  PRIMARY KEY(scope_id,prompt_id,version_id,relation),
  FOREIGN KEY(scope_id,prompt_id) REFERENCES prompts,
  FOREIGN KEY(scope_id,version_id) REFERENCES versions
) STRICT;

-- @ 边界 | events | 采集幂等与下游同步日志。同一事务保存来源及投影变更清单。
CREATE TABLE events (
  event_no INTEGER PRIMARY KEY AUTOINCREMENT, -- 全局单调水位
  scope_id TEXT NOT NULL, -- 事件空间
  source_key TEXT NOT NULL, -- 来源系统、会话、消息、修订及事件类型组成的去重键
  event_type TEXT NOT NULL, -- 输入、成员变更、登记、审批、交付或结束等类型
  payload_ref TEXT NOT NULL, -- 私有事件摘要与受影响记录清单的定位符
  payload_sha256 TEXT NOT NULL CHECK(length(payload_sha256)=64), -- 可用于检测相同 ID 的不同内容
  captured_at TEXT NOT NULL, -- 接收时间
  UNIQUE(scope_id,source_key),
  FOREIGN KEY(scope_id) REFERENCES scopes
) STRICT;

CREATE INDEX idx_prompt_task ON task_prompts(scope_id,prompt_id,task_id);
CREATE INDEX idx_session_owner ON prompts(scope_id,owner_id,sent_at);
CREATE INDEX idx_run_cause ON runs(scope_id,trigger_id,task_id);
CREATE INDEX idx_run_actor ON runs(scope_id,employee_id,started_at);
CREATE INDEX idx_output ON versions(scope_id,run_id);
CREATE INDEX idx_use ON run_inputs(scope_id,version_id);
CREATE INDEX idx_parent ON version_links(scope_id,parent_id,relation);
CREATE INDEX idx_reviews ON reviews(scope_id,version_id,lane,review_no DESC);
CREATE INDEX idx_checks ON checks(scope_id,subject_id,test_id,check_no DESC);
CREATE INDEX idx_catalog ON publications(scope_id,item_id,pub_no DESC);
CREATE INDEX idx_delivery ON delivery_items(scope_id,version_id);
CREATE INDEX idx_transfer ON transfers(src_scope,src_version);
CREATE INDEX idx_incident ON incidents(scope_id,version_id);
CREATE INDEX idx_scope_event ON events(scope_id,event_no);

CREATE VIEW version_info AS
SELECT v.*, i.kind, i.item_key, i.title FROM versions v JOIN items i USING(scope_id,item_id);

CREATE VIEW current_reviews AS
SELECT r.* FROM reviews r WHERE review_no=(SELECT max(x.review_no) FROM reviews x
 WHERE x.scope_id=r.scope_id AND x.version_id=r.version_id AND x.lane=r.lane);

CREATE VIEW current_checks AS
SELECT c.* FROM checks c WHERE check_no=(SELECT max(x.check_no) FROM checks x
 WHERE x.scope_id=c.scope_id AND x.subject_id=c.subject_id AND x.test_id=c.test_id
 AND x.result<>'reported');

CREATE VIEW current_employees AS
SELECT e.* FROM employee_events e WHERE event_no=(SELECT max(x.event_no) FROM employee_events x
 WHERE x.scope_id=e.scope_id AND x.employee_id=e.employee_id);

-- 本版本通过两条审核线且每个声明的用例最新一次有可核验记录。
CREATE VIEW local_pass AS
SELECT v.scope_id,v.version_id,v.kind,v.item_id,v.item_key
FROM version_info v JOIN seals s USING(scope_id,version_id)
JOIN current_reviews o ON o.scope_id=v.scope_id AND o.version_id=v.version_id AND o.lane='owner' AND o.verdict='approve'
JOIN current_reviews l ON l.scope_id=v.scope_id AND l.version_id=v.version_id AND l.lane='leader' AND l.verdict='approve'
WHERE v.uri IS NOT NULL AND NOT EXISTS (
 SELECT 1 FROM version_links d WHERE d.scope_id=v.scope_id AND d.child_id=v.version_id
 AND d.relation='required_test' AND NOT EXISTS (
   SELECT 1 FROM current_checks c WHERE c.scope_id=d.scope_id AND c.subject_id=d.child_id
   AND c.test_id=d.parent_id AND c.result='pass'))
AND NOT EXISTS (SELECT 1 FROM current_checks c WHERE c.scope_id=v.scope_id
 AND c.subject_id=v.version_id AND c.result IN ('fail','blocked'));

-- 采用的公司版本必须仍被批准。项目上提后形成独立、重新审定的公司知识。
CREATE VIEW approved_units AS
SELECT a.* FROM local_pass a JOIN versions v USING(scope_id,version_id)
WHERE a.kind<>'bundle' AND (v.origin<>'adopt' OR EXISTS (
 SELECT 1 FROM transfers t JOIN local_pass src ON src.scope_id=t.src_scope AND src.version_id=t.src_version
 JOIN current_reviews x ON x.scope_id=t.src_scope AND x.review_no=t.source_review AND x.allows_transfer=1
 WHERE t.dst_scope=v.scope_id AND t.dst_version=v.version_id AND t.mode='adopt'));

-- 发布清单必须列明产物、方法和测试。强依赖由清单扁平展开。
CREATE VIEW eligible_bundles AS
SELECT b.* FROM local_pass b WHERE b.kind='bundle'
AND EXISTS(SELECT 1 FROM version_links d WHERE d.scope_id=b.scope_id AND d.child_id=b.version_id AND d.relation='component')
AND EXISTS(SELECT 1 FROM version_links d WHERE d.scope_id=b.scope_id AND d.child_id=b.version_id AND d.relation='skill')
AND EXISTS(SELECT 1 FROM version_links d WHERE d.scope_id=b.scope_id AND d.child_id=b.version_id AND d.relation='required_test')
AND NOT EXISTS(SELECT 1 FROM version_links d WHERE d.scope_id=b.scope_id AND d.child_id=b.version_id
 AND d.relation IN ('baseline','component','skill','required_test','protects')
 AND NOT EXISTS(SELECT 1 FROM approved_units p WHERE p.scope_id=d.scope_id AND p.version_id=d.parent_id));

CREATE VIEW current_publications AS
SELECT p.* FROM publications p WHERE pub_no=(SELECT max(x.pub_no) FROM publications x
 WHERE x.scope_id=p.scope_id AND x.item_id=p.item_id);

-- 先选当前指针，再检查其资格。若已失效，绝不悄悄退回旧版。
CREATE VIEW production_catalog AS
SELECT p.scope_id,b.item_key,p.item_id,p.version_id,p.pub_no,p.recorded_at
FROM current_publications p JOIN eligible_bundles b USING(scope_id,item_id,version_id)
WHERE p.action IN ('publish','rollback');

CREATE TRIGGER member_kind BEFORE INSERT ON memberships WHEN NOT EXISTS (
 SELECT 1 FROM actors a WHERE a.actor_id=NEW.actor_id AND
 (NEW.access='reader' OR (NEW.access='owner' AND a.kind='owner') OR
 (NEW.access IN ('leader','worker') AND a.kind='employee')))
BEGIN SELECT RAISE(ABORT,'inconsistent role'); END;

CREATE TRIGGER owner_input BEFORE INSERT ON prompts WHEN NOT EXISTS (
 SELECT 1 FROM memberships WHERE scope_id=NEW.scope_id AND actor_id=NEW.owner_id AND access='owner')
BEGIN SELECT RAISE(ABORT,'owner identity missing'); END;

CREATE TRIGGER appointment BEFORE INSERT ON employee_events BEGIN
 SELECT CASE WHEN NOT EXISTS (SELECT 1 FROM actors WHERE actor_id=NEW.employee_id AND kind='employee')
 THEN RAISE(ABORT,'employee identity required') END;
 SELECT CASE WHEN NEW.profile_id IS NOT NULL AND NOT EXISTS(
 SELECT 1 FROM version_info WHERE scope_id=NEW.scope_id AND version_id=NEW.profile_id AND kind='profile')
 THEN RAISE(ABORT,'profile required') END;
END;

CREATE TRIGGER can_execute BEFORE INSERT ON runs WHEN NOT EXISTS (
 SELECT 1 FROM current_employees e JOIN memberships m ON m.scope_id=e.scope_id AND m.actor_id=e.employee_id
 JOIN current_employees g ON g.scope_id='org' AND g.employee_id=e.employee_id AND g.state='active'
 JOIN memberships gm ON gm.scope_id='org' AND gm.actor_id=e.employee_id AND gm.active=1
 WHERE e.scope_id=NEW.scope_id AND e.employee_id=NEW.employee_id AND e.event_no=NEW.employee_event
 AND e.state='active' AND m.active=1 AND m.access IN ('leader','worker'))
BEGIN SELECT RAISE(ABORT,'employee unavailable or stale appointment'); END;

CREATE TRIGGER validate_links BEFORE INSERT ON version_links BEGIN
 SELECT CASE WHEN EXISTS(SELECT 1 FROM seals WHERE scope_id=NEW.scope_id AND version_id=NEW.child_id)
 THEN RAISE(ABORT,'sealed links') END;
 SELECT CASE WHEN EXISTS(
 WITH RECURSIVE ancestors(v) AS (SELECT NEW.parent_id UNION SELECT l.parent_id
 FROM version_links l JOIN ancestors a ON l.child_id=a.v WHERE l.scope_id=NEW.scope_id)
 SELECT 1 FROM ancestors WHERE v=NEW.child_id)
 THEN RAISE(ABORT,'lineage cycle') END;
 SELECT CASE WHEN NEW.relation IN ('required_test','skill') AND NOT EXISTS(
 SELECT 1 FROM version_info WHERE scope_id=NEW.scope_id AND version_id=NEW.parent_id
 AND kind=CASE NEW.relation WHEN 'skill' THEN 'skill' ELSE 'test' END)
 THEN RAISE(ABORT,'wrong dependency type') END;
 SELECT CASE WHEN NEW.relation IN ('component','skill','required_test','baseline','protects') AND EXISTS(
 SELECT 1 FROM version_info WHERE scope_id=NEW.scope_id AND version_id=NEW.parent_id AND kind='bundle')
 THEN RAISE(ABORT,'flatten bundle dependencies') END;
END;

CREATE TRIGGER validate_seal BEFORE INSERT ON seals BEGIN
 SELECT CASE WHEN EXISTS(SELECT 1 FROM versions v WHERE v.scope_id=NEW.scope_id AND v.version_id=NEW.version_id
 AND (v.sha256 IS NULL OR (v.origin IN ('promote','adopt') AND NOT EXISTS(
 SELECT 1 FROM transfers t WHERE t.dst_scope=v.scope_id AND t.dst_version=v.version_id))))
 THEN RAISE(ABORT,'missing content or transfer') END;
END;

CREATE TRIGGER validate_transfer BEFORE INSERT ON transfers WHEN NOT EXISTS (
 SELECT 1 FROM version_info s JOIN version_info d ON d.scope_id=NEW.dst_scope AND d.version_id=NEW.dst_version
 JOIN current_reviews r ON r.scope_id=s.scope_id AND r.version_id=s.version_id
 JOIN approved_units a ON a.scope_id=s.scope_id AND a.version_id=s.version_id
 WHERE s.scope_id=NEW.src_scope AND s.version_id=NEW.src_version
 AND d.origin=NEW.mode AND d.kind=s.kind AND s.kind IN ('skill','test','playbook','profile','policy')
 AND r.review_no=NEW.source_review AND r.allows_transfer=1
 AND ((NEW.mode='adopt' AND s.sha256=d.sha256) OR (NEW.mode='promote' AND s.sha256<>d.sha256)))
BEGIN SELECT RAISE(ABORT,'exchange unauthorized or inconsistent'); END;

CREATE TRIGGER validate_checks BEFORE INSERT ON checks BEGIN
 SELECT CASE WHEN NOT EXISTS(SELECT 1 FROM version_info v WHERE v.scope_id=NEW.scope_id AND v.version_id=NEW.test_id AND v.kind='test')
 THEN RAISE(ABORT,'invalid test') END;
 SELECT CASE WHEN NEW.result<>'reported' AND NOT EXISTS(
 SELECT 1 FROM seals s JOIN seals t ON t.scope_id=s.scope_id AND t.version_id=NEW.test_id
 JOIN version_info e ON e.scope_id=s.scope_id AND e.version_id=NEW.report_id AND e.kind='report' AND e.run_id=NEW.run_id
 JOIN runs r ON r.scope_id=e.scope_id AND r.run_id=e.run_id AND r.purpose IN ('test','review')
 WHERE s.scope_id=NEW.scope_id AND s.version_id=NEW.subject_id)
 THEN RAISE(ABORT,'test lacks sealed evidence') END;
END;

CREATE TRIGGER validate_review BEFORE INSERT ON reviews BEGIN
 SELECT CASE WHEN NEW.lane='owner' AND NOT EXISTS(SELECT 1 FROM prompts p JOIN memberships m
 ON m.scope_id=p.scope_id AND m.actor_id=p.owner_id AND m.active=1 AND m.access='owner'
 WHERE p.scope_id=NEW.scope_id AND p.prompt_id=NEW.prompt_id AND p.owner_id=NEW.reviewer_id)
 THEN RAISE(ABORT,'owner prompt mismatch') END;
 SELECT CASE WHEN NEW.lane='leader' AND NOT EXISTS(
 SELECT 1 FROM runs r JOIN memberships m ON m.scope_id=r.scope_id AND m.actor_id=r.employee_id
 WHERE r.scope_id=NEW.scope_id AND r.run_id=NEW.run_id AND m.active=1 AND m.access='leader' AND r.purpose='review'
 AND NOT EXISTS(SELECT 1 FROM versions v JOIN runs b ON b.scope_id=v.scope_id AND b.run_id=v.run_id
 WHERE v.scope_id=r.scope_id AND v.version_id=NEW.version_id AND b.employee_id=r.employee_id))
 THEN RAISE(ABORT,'independent leader required') END;
 SELECT CASE WHEN NEW.verdict='approve' AND NOT EXISTS(SELECT 1 FROM seals s
 WHERE s.scope_id=NEW.scope_id AND s.version_id=NEW.version_id)
 THEN RAISE(ABORT,'unsealed version') END;
END;

CREATE TRIGGER validate_pub BEFORE INSERT ON publications BEGIN
 SELECT CASE WHEN NOT EXISTS(SELECT 1 FROM prompts p JOIN memberships m
 ON m.scope_id=p.scope_id AND m.actor_id=p.owner_id AND m.active=1 AND m.access='owner'
 WHERE p.scope_id=NEW.scope_id AND p.prompt_id=NEW.prompt_id)
 THEN RAISE(ABORT,'publisher required') END;
 SELECT CASE WHEN NEW.action<>'disable' AND NOT EXISTS(SELECT 1 FROM eligible_bundles b
 WHERE b.scope_id=NEW.scope_id AND b.item_id=NEW.item_id AND b.version_id=NEW.version_id)
 THEN RAISE(ABORT,'bundle not eligible') END;
 SELECT CASE WHEN NEW.action='rollback' AND NOT EXISTS(SELECT 1 FROM publications p
 WHERE p.scope_id=NEW.scope_id AND p.item_id=NEW.item_id AND p.version_id=NEW.version_id AND p.action='publish')
 THEN RAISE(ABORT,'no previous publication') END;
 SELECT CASE WHEN NEW.action='disable' AND NOT EXISTS(SELECT 1 FROM current_publications p
 WHERE p.scope_id=NEW.scope_id AND p.item_id=NEW.item_id AND p.version_id=NEW.version_id AND p.action<>'disable')
 THEN RAISE(ABORT,'pointer mismatch') END;
END;

CREATE TRIGGER validate_production_input BEFORE INSERT ON run_inputs BEGIN
 SELECT CASE WHEN NEW.usage='bundle' AND NOT EXISTS(SELECT 1 FROM production_catalog p
 WHERE p.scope_id=NEW.scope_id AND p.version_id=NEW.version_id)
 THEN RAISE(ABORT,'bundle is not live') END;
 SELECT CASE WHEN NEW.usage IN ('baseline','skill','test') AND NOT EXISTS(SELECT 1 FROM approved_units a
 WHERE a.scope_id=NEW.scope_id AND a.version_id=NEW.version_id AND (NEW.usage='baseline' OR NEW.usage=a.kind))
 THEN RAISE(ABORT,'unapproved or wrong input') END;
END;

CREATE TRIGGER validate_delivery BEFORE INSERT ON deliveries WHEN NOT EXISTS(
 SELECT 1 FROM version_info WHERE scope_id=NEW.scope_id AND version_id=NEW.reply_id AND kind='reply' AND run_id=NEW.run_id)
BEGIN SELECT RAISE(ABORT,'reply and run mismatch'); END;

CREATE TRIGGER validate_incident BEFORE INSERT ON incidents BEGIN
 SELECT CASE WHEN NEW.escaped_review IS NOT NULL AND NOT EXISTS(SELECT 1 FROM reviews r
 WHERE r.scope_id=NEW.scope_id AND r.review_no=NEW.escaped_review AND r.version_id=NEW.version_id AND r.verdict='approve')
 THEN RAISE(ABORT,'unrelated review') END;
 SELECT CASE WHEN NEW.found_by_check IS NOT NULL AND NOT EXISTS(SELECT 1 FROM checks c
 WHERE c.scope_id=NEW.scope_id AND c.check_no=NEW.found_by_check AND c.subject_id=NEW.version_id AND c.result='fail')
 THEN RAISE(ABORT,'unrelated check') END;
END;

CREATE TRIGGER run_identity BEFORE UPDATE ON runs
WHEN OLD.state<>'running' OR NEW.state='running' OR NEW.scope_id<>OLD.scope_id OR NEW.run_id<>OLD.run_id
 OR NEW.employee_id<>OLD.employee_id OR NEW.employee_event<>OLD.employee_event OR NEW.task_id<>OLD.task_id
 OR NEW.trigger_id<>OLD.trigger_id OR NEW.trigger_intent<>OLD.trigger_intent OR NEW.parent_run IS NOT OLD.parent_run
 OR NEW.model_ref<>OLD.model_ref OR NEW.harness_ref<>OLD.harness_ref OR NEW.purpose<>OLD.purpose OR NEW.started_at<>OLD.started_at
BEGIN SELECT RAISE(ABORT,'only finalization allowed'); END;

-- 事实表只允许追加。业务变更用新版本、裁决或反向事件表达。
CREATE TRIGGER lock_scopes_update BEFORE UPDATE ON scopes BEGIN SELECT RAISE(ABORT,'immutable scopes'); END;
CREATE TRIGGER lock_scopes_delete BEFORE DELETE ON scopes BEGIN SELECT RAISE(ABORT,'immutable scopes'); END;
CREATE TRIGGER lock_prompts_update BEFORE UPDATE ON prompts BEGIN SELECT RAISE(ABORT,'immutable prompts'); END;
CREATE TRIGGER lock_prompts_delete BEFORE DELETE ON prompts BEGIN SELECT RAISE(ABORT,'immutable prompts'); END;
CREATE TRIGGER lock_prompt_links_update BEFORE UPDATE ON prompt_links BEGIN SELECT RAISE(ABORT,'immutable prompt_links'); END;
CREATE TRIGGER lock_prompt_links_delete BEFORE DELETE ON prompt_links BEGIN SELECT RAISE(ABORT,'immutable prompt_links'); END;
CREATE TRIGGER lock_task_prompts_update BEFORE UPDATE ON task_prompts BEGIN SELECT RAISE(ABORT,'immutable task_prompts'); END;
CREATE TRIGGER lock_task_prompts_delete BEFORE DELETE ON task_prompts BEGIN SELECT RAISE(ABORT,'immutable task_prompts'); END;
CREATE TRIGGER lock_items_update BEFORE UPDATE ON items BEGIN SELECT RAISE(ABORT,'immutable items'); END;
CREATE TRIGGER lock_items_delete BEFORE DELETE ON items BEGIN SELECT RAISE(ABORT,'immutable items'); END;
CREATE TRIGGER lock_versions_update BEFORE UPDATE ON versions BEGIN SELECT RAISE(ABORT,'immutable versions'); END;
CREATE TRIGGER lock_versions_delete BEFORE DELETE ON versions BEGIN SELECT RAISE(ABORT,'immutable versions'); END;
CREATE TRIGGER lock_version_links_update BEFORE UPDATE ON version_links BEGIN SELECT RAISE(ABORT,'immutable version_links'); END;
CREATE TRIGGER lock_version_links_delete BEFORE DELETE ON version_links BEGIN SELECT RAISE(ABORT,'immutable version_links'); END;
CREATE TRIGGER lock_seals_update BEFORE UPDATE ON seals BEGIN SELECT RAISE(ABORT,'immutable seals'); END;
CREATE TRIGGER lock_seals_delete BEFORE DELETE ON seals BEGIN SELECT RAISE(ABORT,'immutable seals'); END;
CREATE TRIGGER lock_employee_events_update BEFORE UPDATE ON employee_events BEGIN SELECT RAISE(ABORT,'immutable employee_events'); END;
CREATE TRIGGER lock_employee_events_delete BEFORE DELETE ON employee_events BEGIN SELECT RAISE(ABORT,'immutable employee_events'); END;
CREATE TRIGGER lock_runs_delete BEFORE DELETE ON runs BEGIN SELECT RAISE(ABORT,'immutable runs'); END;
CREATE TRIGGER lock_run_inputs_update BEFORE UPDATE ON run_inputs BEGIN SELECT RAISE(ABORT,'immutable run_inputs'); END;
CREATE TRIGGER lock_run_inputs_delete BEFORE DELETE ON run_inputs BEGIN SELECT RAISE(ABORT,'immutable run_inputs'); END;
CREATE TRIGGER lock_handoffs_update BEFORE UPDATE ON handoffs BEGIN SELECT RAISE(ABORT,'immutable handoffs'); END;
CREATE TRIGGER lock_handoffs_delete BEFORE DELETE ON handoffs BEGIN SELECT RAISE(ABORT,'immutable handoffs'); END;
CREATE TRIGGER lock_checks_update BEFORE UPDATE ON checks BEGIN SELECT RAISE(ABORT,'immutable checks'); END;
CREATE TRIGGER lock_checks_delete BEFORE DELETE ON checks BEGIN SELECT RAISE(ABORT,'immutable checks'); END;
CREATE TRIGGER lock_reviews_update BEFORE UPDATE ON reviews BEGIN SELECT RAISE(ABORT,'immutable reviews'); END;
CREATE TRIGGER lock_reviews_delete BEFORE DELETE ON reviews BEGIN SELECT RAISE(ABORT,'immutable reviews'); END;
CREATE TRIGGER lock_incidents_update BEFORE UPDATE ON incidents BEGIN SELECT RAISE(ABORT,'immutable incidents'); END;
CREATE TRIGGER lock_incidents_delete BEFORE DELETE ON incidents BEGIN SELECT RAISE(ABORT,'immutable incidents'); END;
CREATE TRIGGER lock_incident_actions_update BEFORE UPDATE ON incident_actions BEGIN SELECT RAISE(ABORT,'immutable incident_actions'); END;
CREATE TRIGGER lock_incident_actions_delete BEFORE DELETE ON incident_actions BEGIN SELECT RAISE(ABORT,'immutable incident_actions'); END;
CREATE TRIGGER lock_transfers_update BEFORE UPDATE ON transfers BEGIN SELECT RAISE(ABORT,'immutable transfers'); END;
CREATE TRIGGER lock_transfers_delete BEFORE DELETE ON transfers BEGIN SELECT RAISE(ABORT,'immutable transfers'); END;
CREATE TRIGGER lock_publications_update BEFORE UPDATE ON publications BEGIN SELECT RAISE(ABORT,'immutable publications'); END;
CREATE TRIGGER lock_publications_delete BEFORE DELETE ON publications BEGIN SELECT RAISE(ABORT,'immutable publications'); END;
CREATE TRIGGER lock_deliveries_update BEFORE UPDATE ON deliveries BEGIN SELECT RAISE(ABORT,'immutable deliveries'); END;
CREATE TRIGGER lock_deliveries_delete BEFORE DELETE ON deliveries BEGIN SELECT RAISE(ABORT,'immutable deliveries'); END;
CREATE TRIGGER lock_delivery_items_update BEFORE UPDATE ON delivery_items BEGIN SELECT RAISE(ABORT,'immutable delivery_items'); END;
CREATE TRIGGER lock_delivery_items_delete BEFORE DELETE ON delivery_items BEGIN SELECT RAISE(ABORT,'immutable delivery_items'); END;
CREATE TRIGGER lock_prompt_refs_update BEFORE UPDATE ON prompt_refs BEGIN SELECT RAISE(ABORT,'immutable prompt_refs'); END;
CREATE TRIGGER lock_prompt_refs_delete BEFORE DELETE ON prompt_refs BEGIN SELECT RAISE(ABORT,'immutable prompt_refs'); END;
CREATE TRIGGER lock_events_update BEFORE UPDATE ON events BEGIN SELECT RAISE(ABORT,'immutable events'); END;
CREATE TRIGGER lock_events_delete BEFORE DELETE ON events BEGIN SELECT RAISE(ABORT,'immutable events'); END;
COMMIT;
