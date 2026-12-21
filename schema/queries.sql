-- 只读示例。调用者先按成员身份授权，所有参数均用绑定值。各查询可独立执行。
-- [latest_skill] 只在同一空间和确切 Skill 内，按版本顺序选当前仍合格的最高版。用于发现和评估升级。
SELECT v.scope_id,v.item_key,v.version_id,v.label,v.revision_no,v.uri,v.sha256
FROM version_info v JOIN approved_units a USING(scope_id,version_id)
WHERE v.scope_id=:scope AND v.item_key=:key AND v.kind='skill'
  AND v.revision_no IS NOT NULL
ORDER BY v.revision_no DESC
LIMIT 1;

-- [resolve] 取出当前组合及其精确依赖。零行意味着不能自动开工。
SELECT pc.scope_id,pc.item_key,pc.version_id AS bundle,l.relation,
       v.item_key AS dependency,v.version_id,v.kind,v.label,v.uri,v.sha256
FROM production_catalog pc
JOIN version_links l ON l.scope_id=pc.scope_id AND l.child_id=pc.version_id
JOIN version_info v ON v.scope_id=l.scope_id AND v.version_id=l.parent_id
WHERE pc.scope_id=:scope AND pc.item_key=:key
  AND l.relation IN ('component','baseline','skill','required_test','protects')
ORDER BY l.relation,v.item_key;

-- [impact] 该输入直接发起哪些执行和产出。其他意图也保留一行，避免遗漏无产物的追问。
SELECT p.prompt_id,tp.intent,tp.task_id,t.milestone_id,r.run_id,r.employee_id,
       v.version_id,v.kind,d.delivery_id
FROM prompts p
LEFT JOIN task_prompts tp USING(scope_id,prompt_id)
LEFT JOIN tasks t ON t.scope_id=tp.scope_id AND t.task_id=tp.task_id
LEFT JOIN runs r ON r.scope_id=tp.scope_id AND r.task_id=tp.task_id
 AND r.trigger_id=p.prompt_id AND r.trigger_intent=tp.intent
LEFT JOIN version_info v ON v.scope_id=r.scope_id AND v.run_id=r.run_id
LEFT JOIN delivery_items d ON d.scope_id=v.scope_id AND d.version_id=v.version_id
WHERE p.scope_id=:scope AND p.prompt_id=:prompt;

-- [trace] 从指定版本递归找祖先，并取出当时触发、执行和版本原因。
WITH RECURSIVE seen(id) AS (
 SELECT version_id FROM versions WHERE scope_id=:scope AND version_id=:version
 UNION
 SELECT l.parent_id FROM version_links l JOIN seen s ON s.id=l.child_id WHERE l.scope_id=:scope
)
SELECT v.version_id,v.label,v.summary,v.source_ref,r.trigger_id,r.employee_id,
       l.relation,l.parent_id,l.detail
FROM seen s JOIN version_info v ON v.scope_id=:scope AND v.version_id=s.id
LEFT JOIN runs r ON r.scope_id=v.scope_id AND r.run_id=v.run_id
LEFT JOIN version_links l ON l.scope_id=v.scope_id AND l.child_id=v.version_id
ORDER BY v.version_id,l.relation,l.parent_id;

-- [review] Owner 对特定输入作出的版本级裁决及其当前有效性。
SELECT r.review_no,r.version_id,r.verdict,r.reason,(c.review_no IS NOT NULL) AS still_latest
FROM reviews r LEFT JOIN current_reviews c USING(scope_id,review_no)
WHERE r.scope_id=:scope AND r.prompt_id=:prompt;

-- [incident] 区分生产者、漏审者和后续修订。
SELECT i.incident_id,i.symptom,i.found_by_prompt,r.employee_id AS author,
       a.reviewer_id AS reviewer,ia.action,ia.version_id AS remedy
FROM incidents i JOIN versions v USING(scope_id,version_id)
LEFT JOIN runs r ON r.scope_id=v.scope_id AND r.run_id=v.run_id
LEFT JOIN reviews a ON a.scope_id=i.scope_id AND a.review_no=i.escaped_review
LEFT JOIN incident_actions ia ON ia.scope_id=i.scope_id AND ia.incident_id=i.incident_id
WHERE i.scope_id=:scope AND i.version_id=:version;

-- [employee] 员工快照及实际执行次数。用于授权 Leader 审核。
SELECT e.event_no,e.profile_id,e.state,e.reason,count(r.run_id) AS runs
FROM employee_events e LEFT JOIN runs r
 ON r.scope_id=e.scope_id AND r.employee_id=e.employee_id AND r.employee_event=e.event_no
WHERE e.scope_id=:scope AND e.employee_id=:employee
GROUP BY e.event_no ORDER BY e.event_no;

-- [withdrawal] 仅公司治理服务可用。查上游撤回会影响哪些项目的当前指针。
SELECT DISTINCT t.dst_scope,t.dst_version,p.item_id,p.version_id AS bundle
FROM transfers t JOIN version_links l ON l.scope_id=t.dst_scope AND l.parent_id=t.dst_version
JOIN current_publications p ON p.scope_id=l.scope_id AND p.version_id=l.child_id
WHERE t.src_scope='org' AND t.src_version=:version AND t.mode='adopt'
 AND p.action<>'disable' AND l.relation IN ('component','baseline','skill','required_test','protects');

-- [milestone] 按唯一消息统计。不同意图可重叠，不能把各列相加当作总数。
SELECT t.milestone_id,count(DISTINCT p.prompt_id) AS prompts,
 count(DISTINCT CASE WHEN p.intent='correct' THEN p.prompt_id END) AS corrections,
 count(DISTINCT CASE WHEN p.intent='follow_up' THEN p.prompt_id END) AS follow_ups,
 count(DISTINCT CASE WHEN p.intent='approve' THEN p.prompt_id END) AS approvals
FROM tasks t JOIN task_prompts p USING(scope_id,task_id)
WHERE t.scope_id=:scope AND t.milestone_id=:milestone
GROUP BY t.milestone_id;
