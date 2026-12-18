# 调查定义落地的迁移实施清单

> 状态：**实施计划**（2026-12-18）。依据 [`investigation-definition.md`](./investigation-definition.md)
> §7 迁出方案与 §8 已采纳决策 D1–D10；执行中如需变更，先回定义稿改决策记录。
>
> 目标终态：
>
> - **调查通道**：只保留 7 个 `EvidenceTable` 题面——`disk` `load` `accounts` `persistence`
>   `exposure` `logins` `telemetry-health`；`investigation_report` 只承载它们。
> - **迁出通道**：
>   - `diagnose` → `command_kind=diagnose`（自检，`wist.selfcheck.agent/v1`，证据 `agent_diagnose_report`）
>   - `sessions` / `packages` → **并入发现/主机清单（discovery）**：复用 `session` / `package` 探针与 `DSNAP` 快照；不新开独立通道
>   - `flow-watch` → `command_kind=watch_flow`（限时观测，流记录 + `wist.watchflow.report/v1`，证据 `watch_flow_report`）
>   - `process` → `command_kind=extract_fact`（`fact_kind=process`，`wist.extfact.process/v1` → Atlas）
> - `topic` 只用于调查通道；历史报告/审计里的旧 topic 与 finding 前缀保留可读。
> - 六条轴、敏感度 6 档、题面注册表单一真源、参数按题强类型全部落地。

---

## P0 契约与词表（wist-contracts / wist-api / wist-evidence）

- [x] `wist-api::status::command_kind` 新增（加性）：
  `DIAGNOSE="diagnose"`、`WATCH_FLOW="watch_flow"`、
  `EXTRACT_FACT="extract_fact"`；同步 `command_kinds` 测试。
- [x] `wist-contracts`：
  - [x] 能力上报桶：`SelfCheckCapabilities{supported}`、
    `WatchFlowCapabilities{supported, platforms}`、`FactExtractionCapabilities{fact_kinds, privileged}`；
    按 `deny_unknown_fields` 加进能力报告结构（**网关先具备解析能力**再发生产者）。
  - [x] 报告 schema 常量：`wist.selfcheck.agent/v1`、`wist.watchflow.report/v1`
    （extfact 已有 `wist.extfact.process/v1`；`sessions`/`packages` 不新开 schema）。
- [x] `wist-evidence`：
  - [x] `Kind` 新增 `agent_diagnose_report`、`watch_flow_report`（只增不改名）；
    保留映射：前者 R30d/paths，后者 R30d/paths（或 metrics）。
  - [x] `InvestigationReport` 信封加性字段 `sensitivity`（6 档有序表：`metrics < paths < commandlines <
    identities < secret_metadata < security_posture`）；缺字段的旧报告按兼容默认处理。
- [x] 题面注册表（D6）：
  - [x] `wist-contracts` 新增 7 个调查题面的完整元数据（`id/title/kind/execution/side_effect/
    platforms/privilege/judgement_mode/sensitivity/report_schema/sections/params_schema/budget`）。
  - [x] 生成或校验：agentd / 网关 / 中心 / 开放面 / 脱敏策略 topic 列表与注册表一致；
    `check-investigation-surfaces.sh` 收敛到 7 题，新增通道词表校验。
  - [x] 模型 `InvestigationSurface`/`InvestigationSection` 补 `logins` 节（模型已有 `logins` 面但节闭集需
    核对）；`sessions/packages/diagnose/process/flow-watch` 从调查闭集迁出；
    各新通道补各自模型/引用既有模块（`doctor` / `discovery` / `work.WatchFlow` / `extended_fact`）。

**验收**：`cargo test`（contracts/api/evidence）全绿；旧报文可解析（默认值）；新字段可被 `deny_unknown_fields` 旧端拒收前先升级网关。

---

## P1 agentd（wist-agentd）

- [x] 把 5 题实现从 `investigate.rs` 拆出到各自通道模块，复用既有采集器，不复制逻辑：
  - [x] `diagnose`：`doctor::checks_after_config` 的异步导出；参数 `{}`；固定预算（30s / 200 findings / detail≤400）。
  - [x] `sessions` / `packages`：不再新开命令通道；沿用 `discovery::session` / `discovery::package`
        探针与 `DSNAP` 快照（主机清单/运行态由既有发现面读取），无 verdict。
  - [x] `flow-watch` → `watch_flow`：临时 WatchFlow 会话（强制 `expires_at`、`rule_id` 由 `command_id` 派生、
        同 id 幂等）；结束时发 `wist.watchflow.report/v1`；流量记录继续走既有流通道。
  - [x] `process` → `extract_fact`：只产 `ProcessExtendedFact`（`DSNAP` / `atlas.in.extfact.v1`），
        不再附带 `IVSREP` 报告；ack 回进程数/跳过数/截断。
- [x] 能力上报：接入 3 个新能力桶（按平台/实现如实上报）；`InvestigationCapabilities.surfaces` 收敛到 7。
- [ ] 本地报告路径按 `command_id` 一份（D7），不再同题覆盖；历史文件保留可读。
- [x] 旧 `investigate topic=<迁出项>` 已退场：不可执行，参数拒绝带新入口提示（不再保留 alias）。
- [ ] 脱敏策略：保留旧 topic 前缀解析历史报告；新通道按各自规则登记（诊断/观测不继承调查报告白名单）。

**验收**：每个新 command kind 的 handler 单测 + 能力上报单测；旧 topic 被拒且有新入口提示；
`investigate` 仅能执行 7 个题面；本地按 `command_id` 落盘。

---

## P2 网关（wist-gateway）

- [ ] `api/investigations.rs`：
- [x] `api/investigations.rs`：
  - [x] `TOPICS` 收敛到 7 个 `EvidenceTable`；`LaunchInvestigationRequest` 移除
    `flow-watch` 的 `duration_seconds/cidrs/ports/ifname`；保留 `disk`/`logins` 参数。
  - [x] 按题强类型参数：跨题/未知参数 400（网关）/ 422（中心）；参数名按 `wist-contracts` 题面 `params` 元数据校验。
  - [x] 旧迁移 topic 下发返回 `topic_moved`（带新端点提示；过渡期按需映射）。
- [x] 新端点（各自能力校验 + G3 配额 + 审计 `requested_by`）：
  - [x] `POST/GET /api/v1/admin/agents/{agent_id}/self-check`（无需调查 grant；admin bearer）。
  - [x] `POST/GET /api/v1/admin/agents/{agent_id}/watch-flows`（TTL/配额/二次确认审计）。
  - [x] `POST/GET /api/v1/admin/agents/{agent_id}/facts/extract`（fact_kind=process）。
- [x] 解析新能力桶（网关先发）；按能力/平台校验入队前拒绝（409/403 语义沿用）。
- [x] 报告目录/证据读取：继续读 7 题 `IVSREP`；新通道结果读口按通道接。

**验收**：`TOPICS` 认证测试收敛；非法参数组合被拒；`topic_moved` 文案；新端点鉴权与能力校验用例。

---

## P3 中心（wist-center / 开放面）

- [x] `INVESTIGATE_TOPICS` 与 7 个 `EvidenceTable` 对齐（去 `flow-watch`；补 `logins` 按管理面需要）；
  管理面新增自检/观测/事实入口（`/api/v1/admin/gateways/{gw}/agents/{id}/self-check` /
  `watch-flows` / `facts/extract`；中心铸号 → gwlinkd → 网关 gateway-plane）。
- [x] `TOPIC_SPECS` 与平台矩阵从注册表生成/校验，不再手写副本（D8：开放面从 `wist-contracts` 注册表派生，排除 `logins`）。
- [x] 开放面：
  - [x] 移除 `flow-watch` 题面（7→6，**不做兼容映射**），文档声明子集；`logins` 是否开放留作后续单独决定。
  - [x] 旧 `flow-watch` 请求直接拒绝（题面 400 / 旧参数 422），不映射到 `watch_flow`。
- [ ] 状态投影：保留 `AgentInvestigationTask` / `AgentInvestigationEntry` / `AgentInvestigationRuntime`
  命名纪律；自检/观测/事实各自展示，不混称"调查数据"。

**验收**：开放面 `capabilities` 与真实可下发能力一致；`flow-watch` 旧请求被拒（不做兼容映射）；
中心无法向旧 agentd 假装新能力成功（unsupported 如实呈现）。

---

## P4 数据面 / 证据 / Atlas

- [x] 数据面复用 `IVSREP` / `DSNAP` 信封：
  - [x] 数据面已有 WPL/OML 按帧标记（`IVSREP:` / `DSNAP:`）通用接收，新 `report_schema` 无需改
    `wp-rules`；证据服务按报告头 `report_schema` 路由到 `agent_diagnose_report` /
    `watch_flow_report`（`wist-evidence/src/api/sink.rs`），旧三字段/未知 schema 行为不变。
  - [x] `sessions` / `packages` 并入 discovery：不新开 `inventory_query` / `wist.inventory.*`
    产物路径，沿用发现快照（`DSNAP`）与主机清单/运行态既有读面。
- [x] 证据服务：新增两个 `kind` 的落库/保留/索引；`investigation_report` 按报告头 `sensitivity`
  推导保留期（D3，不再只靠 `sink.default_sensitivity`）。
- [ ] Atlas extfact：路径不变（`atlas.in.extfact.v1`），只换触发命令，验证去重与合并不回归。

**验收**：sink 路由回归测试（旧 `investigation_report` 行为不变）；新 kind 保留期断言；
inventory 发现快照不产生证据对象；Atlas extfact 合并测试通过。

---

## P5 web / 文档 / 清理（wist-gateway-web, wist-center-web, wist-design）

- [ ] 控制台菜单拆分：调查（7 题）、自检、主机清单（当前会话/软件，沿用发现视图）、流量观测、进程事实；
  各页面按自己的权限与能力展示。
- [ ] 旧调查入口去掉 5 题；历史报告仍可查看。
- [ ] 文档更新：`investigation-surfaces.md` 收敛 7 题；`open-investigation-api.md` 子集（6 题，无 `flow-watch`）；`evidence-service.md` 新 `kind`；`investigation-security-surfaces.md` 标记未实现题面归属。
- [ ] 清理：agentd 旧 alias 已移除；网关旧 topic 保留 400 迁移提示；脱敏策略中已被通道替代的
  条目（历史解析所需保留）。
- [ ] 追加改造：`InvestigationSurface` → `InvestigationTopic` 类型名重命名（D9，可独立 PR）。

**验收**：用户可见页面字段/菜单/错误文案走查；历史报告可读；文档与注册表无漂移。

---

## 发布顺序（跨仓）

```text
contracts/api/evidence（加性常量与结构）
  → gateway（先能解析新能力字段、新端点）
    → agentd（新 handler + 能力上报；旧 alias 已拒绝）
      → center / gwlinkd / web
        → 数据面 wp-rules/wp-infra / 证据 sink 路由
          → web / 文档 / 旧词表收尾
```

- 旧 agentd 收到新 command kind → `unsupported`（如实失败，不假装成功）。
- 旧网关收到新能力字段 → 按 `deny_unknown_fields` 规矩必须**网关先升级**。
- 旧报告、旧 `topic`、旧 `finding.id`、旧 `evidence kind` 不重命名、不回填。

---

## 优先级建议（先做什么）

| 顺序 | 任务 | 为什么先做 |
| --- | --- | --- |
| 1 | P0 契约常量 + 注册表单一真源 + 报告 `sensitivity` | 后续所有仓依赖同一份词表与字段 |
| 2 | P1/P2 的 `extract_fact` | 参数与产物边界最清晰，风险低，可先验证通道拆分模式 |
| 3 | P1/P2 的 `diagnose`（自检） | 复用 `doctor`，改动小；同时解决与 `diagnose_report` 同名冲突 |
| 4 | `watch_flow`（开放面 `flow-watch` 直接移除，不做兼容映射） | 涉及 daemon 会话与第三方 API，放最后做 |
| 5 | P4 证据/数据面 + P5 UI/清理 | 依赖前面产物与 schema 稳定 |
