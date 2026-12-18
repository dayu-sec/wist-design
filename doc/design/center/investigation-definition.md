# 调查定义与正交化（Investigation Definition）

> 状态：**设计稿 / 定义草案**（2026-12-18）。本文先定"调查"的**名词、轴与不变量**；
> 不直接改现有 wire 字段与已发布题面。
>
> 前置：[`investigation-surfaces.md`](./investigation-surfaces.md)（调查面与 R1/R2/R3、G1/G2/G3）、
> [`investigation-security-surfaces.md`](./investigation-security-surfaces.md)（安全向题面、`unknown ≠ ok`）、
> [`evidence-service.md`](./evidence-service.md)（证据产物与保留期）、
> [`open-investigation-api.md`](./open-investigation-api.md)（第三方调查 API）。
>
> 本文要解决的是：**当前"调查"一词同时指题面、命令、报告、证据产物、授权轴与状态视图六层意涵，
> 且题面词表里混装了不同执行形态的能力。** 先把这些层拆开，再给每条轴指定单一归属。

---

## 0. 结论摘要

1. **调查不是一个词，是四个正交名词**：调查通道、题面、调查报告、证据产物。四者各有自己的
   不变量、生命周期与读者，不互相充当对方的定义。
2. **题面必须按"语义形态"分类**：同一 `topic` 闭集里今天混着现场证据表、自检诊断、清单分页、
   限时观测、事实抽取五类能力。形态是题面的**属性**，不能靠"都叫调查"掩盖契约差异。
3. **六条轴相互独立**：题面语义、执行/副作用、判定、平台/特权、敏感度/保留、参数/预算。
   每条轴只有一个真源，禁止在两层各维护一份。
4. **"只读" 只约束目标机持久状态**；平台侧副作用（如 Atlas 扩展事实、限时流量记录）必须显式
   声明为形态属性，不能藏在"调查只读"后面。
5. **敏感度必须贯穿到报告与证据**：报告头携带题面声明的 `sensitivity`，证据服务按
   `kind × sensitivity` 推导保留期；否则"敏感度决定能不能看、留多久"形同虚设。
6. **词表单一真源**：model / agentd / 网关 / 中心 / 开放面 / 脱敏策略 / web 不再各写一份
   `TOPICS`；新增或改名必须经过同一份注册表与 CI 校验。
7. **迁移边界与契约已定**：`diagnose` / `sessions` / `packages` / `flow-watch` / `process` 迁出调查通道，
   调查只保留 `EvidenceTable`（方案见 §7）；其中 `sessions` / `packages` 并入发现/主机清单（discovery），
   不新开独立清单查询通道。其余契约决策 D2–D10 已按推荐采纳（见 §8）。
   实施拆分见 [`investigation-migration-plan.md`](./investigation-migration-plan.md)。

---

## 1. 为什么要重新定义

现状（详见各实现与设计稿）已经出现以下结构性问题：

| 现状问题 | 证据 |
| --- | --- |
| **一词六义** | `InvestigationSurface`（题面）/ `investigate`（命令）/ `InvestigationReport`（报告）/ `investigation_report`（证据产物）/ `investigation_grant`（授权）/ `AgentInvestigationTask`（进度视图）共用"调查" |
| **词表漂移** | 模型 7 题、agentd/网关 12 题、中心开放面 7 题、脱敏策略 12 题；模型缺 `sessions / packages / diagnose / process / flow-watch` |
| **题面形态混装** | `diagnose`（自检）、`packages`（分页清单）、`sessions`（状态清单）、`flow-watch`（限时观测）、`process`（写 Atlas 事实）与"一次性证据表"共用同一闭集 |
| **判定字段重叠** | 题面级 `evidence_only`、报告级 `judged`、finding 级 `verdict`、报告级 `summary.overall` 与人话 `verdict` 同时存在；`evidence_only` 名单在模型与 agentd 各一份 |
| **敏感度悬空** | 设计稿 3 档、模型/证据服务 6 档；报告信封没有 `sensitivity`；证据服务用部署级 `default_sensitivity`（默认 `paths`）统一落库 |
| **参数是并集** | 网关请求体平铺 `disk` + `logins` + `flow-watch` 全部参数；中心管理面拒 `path`，开放面拒所有参数；非法组合可被构造 |
| **平台/特权分四处** | 模型 `platforms`/`privilege`、契约 `InvestigationCapabilities{surfaces, privileged}`（无 platform）、中心 `TOPIC_SPECS.platforms`、finding 的 `unknown/coverage` |
| **落点五份** | agentd `state/investigations/<topic>.json`（同题覆盖）、网关 `data/ivsrep/*.jsonl`、证据服务 COS+索引、ack 摘要、状态投影 |

因此不再在旧定义上打补丁，而是先把名词与轴固定下来。

---

## 2. 四个正交名词

### 2.1 调查通道（`InvestigationChannel` / 一次 `InvestigationCommand`）

**定义**：经控制面下发、在目标 Agent 上执行的一次**目标机只读、有界、可审计**的操作；是载体与机制，
不是题面语义。

不变式：

- **C1 目标机只读**：不修改目标机的持久状态（不写配置、不重启/停止服务、不删除或改写文件）。
  允许只读系统调用与读取接口。**平台侧副作用不属于"只读"的豁免**，必须由题面形态显式声明
  （`SideEffect`，见 §3.2）；未声明即视为不允许。
- **C2 有界**：每次执行必须受题面预算约束（条目 / 时长 / 深度 / 输出大小），超限必须如实标
  `truncated` / `rows_omitted`，不得静默截断或假装完整。
- **C3 可关联**：`command_id` 贯穿命令、ack、报告与证据产物；一次命令至多一份主报告。
- **C4 独立于采集面**：不依赖采集面就绪度（`FamilyReadiness`）、数据面上送开关
  （`AgentUplinkGrant`）与常驻工作（`StandingWork`）。采集链坏掉时调查通道仍须可用。

**不包含**：通道不决定"题面问什么"，也不把任何非题面能力（自由命令、脚本、ActionPlan）纳入。
需要改机器走 `ActionPlan`（`wist-exec`，有审批与回滚）。

### 2.2 题面（`InvestigationTopic`，存量类型名 `InvestigationSurface`）

**定义**：平台无关的**闭集词表项**，描述"要一次性问清什么"；每个题面声明 §3 的六条轴元数据与
带版本的报告契约。协议值仍统称 `topic`（`params.topic`、`surface_id`、`finding.id` 前缀同源）。

规则：

- **只增不改名**：语义变了就出新 `topic` 并 deprecated 旧的；`id` 进入协议、审计与历史数据。
- **平台差异是数据不是标识**：不支持某平台由题面元数据 `platforms` 表达，不拆新 `id`。
- **不与采集面共用授权轴**：不参与面就绪度与数据面上送闸门（对应 C4）。
- **完整元数据必须有唯一真源**（§5），模型只定形状与闭集，具体值放注册表。

### 2.3 调查报告（`InvestigationReport`）

**定义**：一次调查命令的执行产物，按 `command_id` 唯一、不可变；包含 `command_id`、`topic`、
`report_schema`、`observed_at`、`boot_id` / `boot_time`、`sensitivity`、`judged`、`findings`、
`limits`、`summary`、`verdict`。

- `finding` 回答一个具体小问句，`finding.id` 是稳定节标识（`<topic>.<section>`，例外见 §5.3）；
  `finding.verdict ∈ {Ok, Warn, Fail, Unknown}`；**`Unknown` 是一等状态**，读不到 ≠ 正常。
- `coverage{checked, denied, skipped}` 表达一节的覆盖三态；`limits` 是人话能力边界。
- 完整正文走数据面 `IVSREP` 帧并按 `command_id` 归档；控制面 ack 只带摘要（≤ 约定字数）。
- 报告是本域协议对象，不是存储对象；**不承担证据服务的授权/保留语义**。

### 2.4 证据产物（`EvidenceArtifact`，`kind = investigation_report`）

**定义**：证据服务中承接调查报告的不可变对象与索引行（COS 私有桶 + 索引），由数据面 sink 写入，
中心只持 `evidence_ref`。

- 报告 → 证据产物的映射是归档关系：一个 `command_id` 对应一条证据产物（幂等键 `cmd_id`）。
- **敏感度、保留期、可见范围、删除凭证由证据服务按 `kind × sensitivity` 负责**；
  报告必须携带 `sensitivity`（来源于题面注册表，不由调用方传入，见 §3.5）。
- "证据"一词在本文里只用于 `EvidenceArtifact` 与 `finding` 的**证据行**（建议 UI/文案区分
  "证据行"与"证据产物"）；`evidence_only` 的含义另见 §3.3，不再混用。

### 2.5 明确不属于以上四个名词

| 概念 | 归属 | 为什么不是"调查" |
| --- | --- | --- |
| `diagnose` / `doctor` | agent 自检 | 回答"agent 自己为什么不对"；检查项固定，不是按现场题目给证据 |
| `CollectionFamily` | 采集面 | 持续事件流、常驻工作、数据面授权轴 |
| `DiscoveryAspect` / inventory | 发现面 | 周期、全量、舰队视角的状态快照 |
| `WatchFlow` / host flow | 流量观测 / 采集侧 | 有时间窗口的持续会话，属于临时采集而非一次性报告 |
| `ProcessExtendedFact` | 资产事实 / Atlas enrichment | 把结构化事实写进图谱，是平台状态写入，不是报告 |
| `ActionPlan` / `wist-exec` | 处置执行 | 会改机器，必须审批与回滚 |
| 证据服务其它 `kind` | 证据产物 | `diagnose_report` / `command_log` / `action_output` 等各有产生方，不在调查题面内 |

> 上表同时是 §7 迁出方案的落点说明：本次已决定保持"调查"为"一次性只读证据表"的严格定义，
> 今天已经混入词表的 `diagnose` / `sessions` / `packages` / `flow-watch` / `process`
> 迁往各自通道（§7），不再统称"调查题面"。§3.1 的 `TopicKind` 仍作为形态分类术语保留，
> 供各通道描述自己的产物形态。

---

## 3. 六条正交轴（每题面声明，单一归属）

每条轴解决一个问题，值域与校验责任唯一；跨轴组合不得互相冒充。

### 3.1 轴 A：题面语义形态（`TopicKind`）

**问的是哪类问题**，与执行方式/判定/权限无关。

| `TopicKind` | 定义 | 典型产物 | 当前题面（现状） | 建议 |
| --- | --- | --- | --- | --- |
| `EvidenceTable` | 一次性现场状态证据表，按节回答"现在是什么样" | 报告（小、≤64KiB 上限，超限丢行） | `disk` `load` `accounts` `persistence` `exposure` `logins` `telemetry-health` | **保留在调查通道** |
| `SelfCheck` | agent 自身配置/身份/服务/连通的自检，检查项固定 | 报告（固定检查项） | `diagnose` | 建议迁回自检通道（或明确单列形态，不计入主机调查） |
| `InventoryQuery` | 状态清单，可分页/多次取全量 | 分页清单 / DSNAP | `sessions` `packages` | 并入发现/主机清单（discovery），不新开通道 |
| `BoundedWatch` | 在有限时间窗口内采事件/会话，到期自动停止 | 窗口结束报告 + 流量记录 | `flow-watch` | 建议归限时观测通道（WatchFlow），不属一次性报告 |
| `FactExtraction` | 采样并产出结构化事实，报告只是附带 | 报告 + `ExtendedFact` 写 Atlas | `process` | 建议归事实抽取通道，或保留但显式声明平台副作用 |

规则：

- `TopicKind` 是闭集；新增形态必须先定义其执行/副作用/判定/预算契约。
- 题面注册表必须声明 `kind`；消费方（网关/中心/UI）按 `kind` 渲染与限制，不猜语义。

### 3.2 轴 B：执行形态与副作用（`ExecutionShape` + `SideEffect` + `Budget`）

| 维度 | 值域 | 说明 |
| --- | --- | --- |
| `execution_shape` | `one_shot` / `bounded_window` / `paged` | `one_shot` = 一次命令一份报告；`bounded_window` 需 `duration` 参数与到期终止；`paged` 需游标与上限 |
| `side_effect` | `none` / `atlas_extfact` / `flow_records`（闭集，按需扩展） | 目标机只读恒真（C1）；这里只声明**平台侧**产物；`none` = 仅报告/证据 |
| `budget` | `max_entries` / `max_seconds` / `max_depth` / `max_duration` / `max_bytes` | 每题必须给出具体值（R2），agentd 强制执行，网关不得放宽；超限如实标 `truncated` |

规则：

- R1（只读）在这里落为：`side_effect` 只能在闭集内且被授权方知晓；`BoundedWatch`/`FactExtraction`
  若留在调查通道，也必须走同一份预算与审计，不允许"扩展口"。
- R2（有界）在这里落为：没有 `budget` 的题面不许登记；`flow-watch` 的 `duration` 是执行形态参数，
  不是脱离预算的特权。
- 通道级资源限制（每 agent 并发 1、队列深度、每小时配额、TTL、单报告大小）属于 G3，不属于题面预算。

### 3.3 轴 C：判定轴（`JudgementMode` + `Verdict`）

| 维度 | 值域 | 说明 |
| --- | --- | --- |
| `judgement_mode` | `judged` / `evidence_only` / `center_enriched` | 题面级唯一声明；`judged` = 本机做安全判定；`evidence_only` = 只出证据不做安全判定；`center_enriched` = 本机只出证据、结论由中心 enrichment 产生（如软件漏洞） |
| `judged`（报告字段） | bool | **由 `judgement_mode` 派生**，不是独立真源；`evidence_only`/`center_enriched` 恒 `false` |
| `finding.verdict` | `Ok` / `Warn` / `Fail` / `Unknown` | 节级判定；`Unknown` 是一等状态 |
| `summary.overall` | `ok` / `warn` / `fail` / `unknown` | 由 finding 聚合，优先级 `Fail > Warn > Unknown > Ok` |
| `report.verdict` | 人话摘要 | 由计数与首要问题生成；`judged=false` 时只能说"N 项证据"，**绝不能说"全部正常"** |

规则：

- 题面注册表只有一个 `judgement_mode`；`EVIDENCE_ONLY_TOPICS` 这类名单不再手工维护两份。
- `center_enriched` 的结论不写入边缘 `verdict`；中心 enrichment（如 CVE 判定）作为派生对象另行表达。
- `Unknown` 不影响退出码；非 root / 平台不支持 / 源不存在都必须落到 `Unknown` + `coverage`，
  不能降级成 `Ok`。

### 3.4 轴 D：平台与特权（`platforms` + `privilege` + 运行时能力）

| 层 | 归属 | 现状要点 |
| --- | --- | --- |
| 题面元数据 | `platforms`（闭集：`linux` / `macos` / `windows`）+ `privilege`（`none` / `optional_root` / `required_root`） | 模型已定义形状，但具体值不在模型 |
| 运行时事实 | `InvestigationCapabilities{surfaces, privileged}` + 平台可推断 | 契约目前**没有** `platform` 字段；设计稿示例里的 `platform` 已过期 |
| 单节答案 | `finding.verdict = Unknown` + `coverage{checked,denied,skipped}` + `limits` | 表达"能跑但答不全"的实际情况 |

规则：

- **不把平台矩阵硬编码在多个消费方**：中心 `TOPIC_SPECS`、UI 菜单、网关白名单统一从题面注册表读取。
- 运行时 `privileged=false` 只决定"答案是否完整"的提示；题面声明 `required_root` 且实际非 root 时，
  相关节必须 `Unknown`，不得显示 `Ok`。
- "部分答案"不是题面级布尔，而是节级 `coverage`/`unknown` 的表达；题面级 `privilege` 只描述前提。

### 3.5 轴 E：敏感度与保留（`Sensitivity`）

- **唯一词表**：沿用模型/证据服务的 6 档有序表：
  `Metrics < Paths < CommandLines < Identities < SecretMetadata < SecurityPosture`。
  设计稿旧版 3 档（metrics/paths/commandlines）作废，只保留历史映射说明。
- **报告头携带 `sensitivity`**：值由题面注册表给出（不允许调用方在请求里指定），随 `IVSREP`
  落证据服务，作为索引字段；旧报告缺该字段时，证据服务按下发方部署配置兼容处理，
  不能反过来覆盖新报告的声明。
- **保留期**：`retention_class = f(kind=investigation_report, sensitivity)`（见证据服务 D10），
  不由写入方声明；网关本地 7 天是可见窗口兜底，不替代证据服务的保留策略。
- **读取授权**：证据服务按读取方 `max_sensitivity ≥ artifact.sensitivity` 判定；网关/中心读报告
  正文的路径必须与证据服务同一口径，不能绕过敏感度轴。
- **脱敏**：由敏感度档位驱动的规则组 + 永不回传清单（agentd 的 `redaction-policy.toml` 继续作为
  规则正本，但规则按 `sensitivity` 归类，而不是仅按 `topic` 前缀归类；题面前缀登记仍保留作
  一题一清单校验）。
- **不记录正文**（安全向第 4 问）：调查不得成为绕过 `AgentUplinkGrant` 读取文件/日志正文的侧信道。

### 3.6 轴 F：参数与预算契约（`Params` + `Budget`）

- **每题强类型参数 schema**：参数名、类型、默认值、区间、是否必填，全部属于题面注册表；
  协议里 `params` 是按 `topic` 选择的结构，不再是一个平铺的并集。
- **契约可构造即合法**：不允许出现 `topic=disk` 同时带 `cidrs` 这种"能过 schema 但运行时忽略"
  的组合；未知参数、跨题参数一律拒绝（网关 400/422，中心/开放面同一校验）。
- **三处入口一致**：网关 admin、中心管理面、开放面使用同一份题面 schema；若开放面有意只开放
  子集（目前 7 题、无参数），必须显式声明为子集规则并报错说明，不是各自维护一份词表。
- **预算与配额分离**：题面 `budget` 是单次执行上限（agentd 强制）；通道级 `quota` / 队列 / TTL /
  并发是调度资源（网关强制），两者不在一个字段里混写。
- `params` 的错误必须可诊断：未知参数、类型不对、越界、当前题面不适用，分别有明确错误码。

---

## 4. 通道级闸门与生命周期（跨题面共用）

### 4.1 四道闸

| 闸 | 回答 | 归属 | 与轴的关系 |
| --- | --- | --- | --- |
| **G1 授权**（调用者） | 这个调用者能否对**这台机器**发起这个题面 | 网关/中心：角色 + 上界 `allowed_topics` + 按 agent `investigation_grant`（默认全关） | 与题面无关的调用者轴 |
| **G2 能力**（机器） | 这台 agent 是否实现、平台/特权是否满足 | agent 上报 `InvestigationCapabilities`；网关入队前校验 | 轴 D 的运行时侧 |
| **G3 资源**（现场） | 现在跑会不会伤业务 | 网关：并发、队列、配额、TTL、报告大小；agentd：题面预算 | 轴 B/F 的资源侧 |
| **G4 结果读取**（新增明确） | 谁能看这份**报告/证据产物**、留多久 | 证据服务：`max_sensitivity` + 保留期；中心只持 `evidence_ref` | 轴 E |

说明：G1 只授权"下发"，不自动授权"读取"；报告读取与证据归档走 G4 的敏感度/保留轴。
（当前实现的"grant 只影响下发、不影响已落盘报告读取"要在文档与接口上明确说清，避免误以为同一轴。）

### 4.2 生命周期与投影（不再都叫"调查"）

| 投影 | 定义 | 标识 | 备注 |
| --- | --- | --- | --- |
| 命令记录 | 一次下发及其状态机 | `command_id` | 控制面队列 |
| ack 摘要 | 控制面回执，≤ 约定字数 | `command_id` | 不含正文 |
| 报告 | 完整 `InvestigationReport` | `command_id` | 数据面 `IVSREP`；本机一份 |
| 证据产物 | 证据服务对象 + 索引 | `command_id` / `artifact_id` | `kind=investigation_report` |
| 状态：任务进度 | `AgentInvestigationTask` | `command_id` + `topic` | 答"这条命令跑到哪了" |
| 状态：数据清单条目 | `AgentInvestigationEntry` | `command_id` + `topic` | 答"这台机器有什么报告"（不含正文） |
| 状态：运行态 | `AgentInvestigationRuntime` | `agent_id` | 队列头、排队数、配额快照 |

命名纪律：

- "调查数据"只用于 `AgentInvestigationEntry`（摘要），不指报告正文或证据产物；
- "调查任务"只用于 `AgentInvestigationTask` / 命令进度；
- 报告正文与证据产物按 `command_id` 取，不再叫"调查数据"。
- 本机报告落点建议按 `command_id` 区分或明确"同题只留最新一份 + 证据库按命令归档"的取舍
  （见 §8 D7）。

---

## 5. 单一真源与对齐机制

### 5.1 题面注册表（唯一真源）

一份机器可读的题面注册表，至少包含：

```text
id, title, summary, kind(TopicKind), execution_shape, side_effect,
platforms[], privilege, judgement_mode, sensitivity,
report_schema, sections[], params_schema, budget{...},
evidence_only 派生（= judgement_mode != judged）
```

落点（已定，见 §8 D6）：

1. **模型定形状 + 注册表定值**：模型 `Control.Agent.Investigation` 保留 `variant InvestigationSurface`
   与各轴的闭集；具体值放 `wist-knowledge`（沿用 `DiscoveryAspectPolicy` 的先例，带版本与发布顺序）；
2. **代码注册表**：`wist-contracts` 新增 `investigation_topics.toml`（或 Rust 常量）作为真源，
   model 用脚本校验与之一致。

无论选哪种，**禁止各端各维护 TOPICS 列表**。消费方：

- agentd：注册表驱动 `TOPICS`、`execute`、capabilities、脱敏策略前缀登记；
- 网关/中心/开放面/web：菜单、校验、平台矩阵、错误信息从同一份生成或校验；
- 证据服务：`topic → sensitivity` 映射从报告头或注册表读取，不再只靠部署默认值；
- CI：对端仓一致性检查（沿用 `scripts/check-investigation-surfaces.sh` 思路），不等即红。

### 5.2 词表规则

- `topic`、`section`、`TopicKind`、`platform`、`Sensitivity`、`SideEffect`、`JudgementMode`
  都是闭集；新增值是加性变更，语义变更必须新 id。
- 模型 `InvestigationSurface` / `InvestigationSection` / 各泛型 variant 必须**补齐实际在线题面**
  （当前缺 5 题），否则"闭集"只是旧文档的愿望。

### 5.3 节标识（`finding.id`）

- 默认 `<topic>.<section>`；当前已存在例外：
  - `telemetry-health` → `telemetry.*`
  - `sessions` → `session.*`（单数）
  - `flow-watch` → `flow-watch.*`
  - `diagnose` / `process` / `packages` 各自前缀
- 例外必须登记在注册表（与脱敏策略 `id_prefixes` 同源），不再靠注释约定。

### 5.4 报告版本

- `report_schema = wist.investigation.<topic>/v1` 保持不变；字段只做加性变更，语义变更升版本。
- 新增字段（如 `sensitivity`）必须考虑旧消费者：旧网关/旧 web 按未知键处理；旧报告缺字段时
  证据服务与渲染端按兼容默认值处理，不能把"没报"当成"可以忽略敏感度"。

---

## 6. 十二个现存题面的归类（按形态轴）

| topic | 形态（现状） | 是否留在"调查"（建议） | 关键契约差异 |
| --- | --- | --- | --- |
| `disk` | `EvidenceTable` | ✅ 保留 | 预算三重；`truncated` / `unreadable` / `depth_limited` 三态 |
| `load` | `EvidenceTable` | ✅ 保留 | 采样窗口；不放 argv |
| `accounts` | `EvidenceTable` | ✅ 保留 | root 必需部分节 `Unknown`；身份敏感档 |
| `persistence` | `EvidenceTable` | ✅ 保留 | 只出证据为主 |
| `exposure` | `EvidenceTable` | ✅ 保留 | 只出证据不做安全判定（`evidence_only`） |
| `logins` | `EvidenceTable` | ✅ 保留 | 轮转文件上限、来源聚合、身份敏感档 |
| `telemetry-health` | `EvidenceTable` | ✅ 保留 | 检查采集链健康，但不依赖采集面授权（C4） |
| `diagnose` | `SelfCheck` | 已定迁出 → 自检通道（§7.1） | 检查项固定、复用 `doctor`；与 `diagnose_report` 概念易混 |
| `sessions` | `InventoryQuery` | 已定迁出 → 并入发现/主机清单（§7.2） | 当前状态清单、Windows 先行 |
| `packages` | `InventoryQuery` | 已定迁出 → 并入发现/主机清单（§7.2） | 可分页全量；与 `DiscoveryAspect.Package` 重复 |
| `flow-watch` | `BoundedWatch` | 已定迁出 → 限时观测通道（§7.3） | 持续时间 1..=1800s；daemon 临时会话与流量采集 |
| `process` | `FactExtraction` | 已定迁出 → 事实抽取通道（§7.4） | 产出 `ExtendedFact`；平台侧状态写入 |

> 若产品决定保留统一入口（一次下发可覆盖全部 12 题），则退让方案是：
> 全部按 `TopicKind` 显式分类、补齐各形态的执行/副作用/预算契约，并接受"调查通道 ≠ 一次性证据表"
> 的更宽定义；但仍必须完成 §3 的轴拆分与 §5 的单一真源，否则定义仍不清晰。
>
> 无论采纳哪种，**本次定义先把"调查" = 四名词 + 六条轴固定下来**，归类是落点决策，不改变轴本身。

---

## 7. 迁出题面的落点方案（建议）

> D1 已确认：`diagnose` / `sessions` / `packages` / `flow-watch` / `process` **迁出调查通道**。
> 调查通道收敛为 7 个 `EvidenceTable` 题面：`disk` `load` `accounts` `persistence` `exposure`
> `logins` `telemetry-health`（与当前模型 `InvestigationSurface` 的 7 项恰好对齐）。

### 7.0 共同原则

1. **一个迁出能力进自己的通道**：有自己的 `command_kind`、词表/参数 schema、能力上报桶、授权轴、
   结果落点与 UI 入口；不借用调查的 G1 按题 grant，不复用 `investigation_report` 产物。
2. **加性发布**：新 command kind 常量加在 `wist_api::status::command_kind`；旧 agentd 回 `unsupported`
   是如实降级；能力上报新字段按 `deny_unknown_fields` 规矩**网关先发**。
3. **历史可读**：已落盘的旧 `investigation_report`、旧 `topic`、旧 `finding.id` 保留可读，
   不重命名、不回填；新产物不再进入 `kind=investigation_report`。
4. **迁移收口**：agentd 不再执行旧 `investigate topic=<迁移项>`（`diagnose` / `process` /
   `flow-watch` / `sessions` / `packages` 一律拒绝并带新入口提示）；网关旧 topic 返回
   `investigation_topic_moved` 并给出新端点；开放面 `flow-watch` 直接移除、不做兼容映射
   （见 §7.3）。
5. **不新增数据面帧**：优先复用既有 `IVSREP` / `DSNAP` 信封，靠 payload 的 `report_schema` /
   `schema` 路由；需要证据服务新 `kind` 时按加性 `Kind` 扩展。

### 7.0.1 通道总览

| 原 topic | 目标通道 | 新 command kind | 主要产物 / schema | 授权轴 | UI 入口 |
| --- | --- | --- | --- | --- | --- |
| `diagnose` | 自检通道 `SelfCheck` | `diagnose` | `wist.selfcheck.agent/v1` → 证据 `agent_diagnose_report`（过渡期可 `command_log`） | admin/operator + 审计（独立开关，不用调查 grant） | Agent 详情「自检」 |
| `sessions` / `packages` | 发现面 `Discovery`（无新通道） | —（并入 discovery 的 `session` / `package` 方向） | `DSNAP` 发现快照 → 主机清单/运行态（Atlas/field 读取） | 发现/资产读权限（不用调查 grant） | 主机详情「当前会话」、软件清单页（既有发现视图） |
| `flow-watch` | 限时观测通道 `BoundedWatch` / WatchFlow | `watch_flow` | WatchFlow 会话 + 流记录；终态 `wist.watchflow.report/v1` → 证据 `watch_flow_report` | 流量观测/采集侧授权 + G3 + 强制 TTL | 主机流「限时观测」 |
| `process` | 事实抽取通道 `FactExtraction` | `extract_fact`（`fact_kind=process`） | `wist.extfact.process/v1` → 数据面 `DSNAP`（`atlas.in.extfact.v1`）→ Atlas | 资产/事实写权限 | 进程视图「刷新进程事实」 |

### 7.0.2 `topic` 术语的去向

**`topic` 不消失，但只在调查通道里使用**：它是调查题面的协议 id，出现在 `params.topic`、
`report.topic`、`finding.id` 前缀与 `investigation_grant` 的键里；迁出后调查通道仍保留 7 个
topic（`disk` `load` `accounts` `persistence` `exposure` `logins` `telemetry-health`）。

迁出能力**不再把 `topic` 当协议字段**，各自用自己的选择器/形态：

| 原 topic | 新通道的选择器 | 说明 |
| --- | --- | --- |
| `diagnose` | 无选择器（由 command kind `diagnose` 自带语义） | 固定检查集；未来可选 `profile` 参数 |
| `sessions` / `packages` | 不适用：并入 discovery（`session` / `package` 发现方向），不是独立调查通道的选择器 |
| `flow-watch` | 无选择器（command kind `watch_flow` + 规则参数） | `rule_id` 从 `command_id` 派生 |
| `process` | `fact_kind`（`process`） | 事实抽取的选择器；闭集可扩展其他 fact_kind |

为什么不再共用 `topic`：`topic` 与调查的 `InvestigationReport`、`wist.investigation.<topic>/v1`
schema、每面 grant、finding.id 前缀绑定；让迁出通道也填 `topic` 会把调查契约重新拖回它们。
若需要一个**跨通道的全局能力目录**（例如控制台菜单/开放面 `capabilities`），另给只读的
`capability_catalog`，每条显式写 `{channel, selector_type, selector, ...}`，而不是把所有东西
都叫 `topic`。历史报告与审计里的旧 `topic` 值（如 `process`）保留为历史标识，不再作为新下发入口；
旧 `finding.id` 前缀不改。

### 7.1 `diagnose` → 自检通道（SelfCheck）

- **为什么迁出**：回答的是「agent 自己为什么不对」，检查项固定、复用 `doctor`；与主机现场的
  一次性证据表不同。且 `diagnose_report` 已是 gwlinkd 的网关体检报告 `kind`，同名不同物。
- **命令**：`command_kind::DIAGNOSE = "diagnose"`；`params = {}`（保留 `profile` 字段位，v1 固定检查集）；
  执行复用 `doctor::checks_after_config`（CLI `wist-agentd diagnose` 与网关下发同一实现）。
- **能力上报**：`SelfCheckCapabilities { supported: bool }`（加性）；平台差异仍按实现判断。
- **结果**：报告 schema `wist.selfcheck.agent/v1`；沿用 Finding/Verdict 形状（`Ok/Warn/Fail/Unknown`，
  `judged=true`），但**不复用** `wist.investigation.*` 与 `topic` 字段；
  证据产物 **新增 `kind = agent_diagnose_report`**（加性；语义 = agent 自检，区别于 gwlinkd 的
  `diagnose_report`；默认保留 30 天、敏感度 `paths`）。证据 sink 未就绪时过渡期可先落 `command_log`。
- **预算**：固定 `max_seconds=30`、`max_findings=200`、`detail ≤ 400` 字符；超限如实标 `limits`。
- **权限**：admin bearer + 审计 `requested_by`；不占用调查 grant。若产品要求按人/按机控制，另开
  `self_check` scope/开关，不挂在 `investigation_grant` 上。
- **API / UI**：`POST /api/v1/admin/agents/{agent_id}/self-check` + `GET …/self-check/{command_id}`；
  页面从「调查」移到 Agent 详情「自检」。开放面不提供（保持子集之外）。
- **迁移**：已收口——agentd 拒绝 `investigate topic=diagnose` 并提示 `command_kind=diagnose`；
  网关旧 topic 返回 `investigation_topic_moved`；历史报告可读。

### 7.2 `sessions` / `packages` → 并入发现 / 主机清单（discovery）

- **为什么迁出且不新开通道**：两者都是「状态清单」，不是按题给证据；discovery 已有同名方向
  （`DiscoveryAspect.Session` / `DiscoveryAspect.Package`，探针 `discovery/session.rs`、`discovery/package.rs`），
  经周期 `DiscoverySnapshot`（`DSNAP` 帧）进入主机清单/运行态数据流（Atlas/field 读取）。
  再开一条独立的 `inventory_query` 命令通道只会复制同一份采集与存储。
- **终态**：调查通道只保留 7 个 `EvidenceTable` 题面；**不新增 `command_kind` / 能力上报桶 /
  `wist.inventory.*` schema / 管理面查询端点**（曾提出的 `inventory_query` 通道已彻底移除）。
  `sessions` / `packages` 作为独立调查题面的协议 id 仅保留为历史标识，不再进入调查 `TOPICS`
  与能力上报。
- **数据生产**：由 discovery 的 `session` / `package` 探针按 discovery 策略周期采集并随
  `DiscoverySnapshot` 上送（`DSNAP`）；如需触发即时重采，走既有 discovery 刷新机制，不新开
  专用命令 kind。
- **结果与读取**：沿用发现快照的数据流与主机清单/运行态读面（Atlas / field 页面），不产生
  `investigation_report`，也不写入证据服务（状态不是某次动作的产物）。
- **权限 / 闸门**：发现 / 资产读权限，不走调查 `investigation_grant`。
- **迁移**：已收口——旧 `investigate topic=sessions|packages` 不可执行，拒绝提示指向 discovery 的
  `session` / `package` 方向；网关侧旧题面下发直接返回 `investigation_topic_moved`。
  历史 `investigation_report` 保持可读。

### 7.3 `flow-watch` → 限时观测通道（BoundedWatch / WatchFlow）

- **为什么迁出**：有限时间窗口（1..=1800s），会在 daemon 建立临时 WatchFlow 采集会话，期间持续
  产出流量记录（`SideEffect = flow_records`）；不是一次性报告。
- **命令**：`command_kind::WATCH_FLOW = "watch_flow"`；`params`：
  `{ duration_seconds: 1..=1800 (默认 600), cidrs?: [CIDR], ports?: [1..=65535], ifname?: "" }`；
  `rule_id` 由 `command_id` 派生（现有 `flow_watch_rule_id` 规则保留），同 `command_id` 幂等，
  **强制 `expires_at`**。v1 不支持提前停止（到期自动停）；若产品要求提前停，另加 `watch_flow_stop`
  command kind（同一授权与审计），不在调查里开扩展口。
- **能力上报**：`WatchFlowCapabilities { supported: bool, platforms: ["linux"] }`（Linux eBPF/tc）。
- **结果 / 落点**：流量记录继续进现有主机流数据面/存储（不进证据服务）；窗口结束摘要
  `wist.watchflow.report/v1`（规则/窗口/采集是否启动/记录数/结束原因）→ 证据 **新增
  `kind = watch_flow_report`**（加性；敏感度按 `paths/metrics`，默认 30 天）；过渡期可先落
  `command_log`。不适用 `judged` 的“正常/安全”结论（不能把“采到 N 条”说成健康）。
- **权限 / 闸门**：流量观测/采集侧授权（`flow:watch` scope 或独立 grant，不用调查 grant）；
  G3 配额 + 单次最大 1800s + 审计 `requested_by`；UI 二次确认「将观测 N 分钟内网会话」。
- **API / UI**：`POST /api/v1/admin/agents/{agent_id}/watch-flows`（创建）、`GET …/{command_id}`
  （状态/剩余时间/记录数）；页面放「流量观测」而非「调查」。
- **开放面（已确认，2026-12-18）**：**直接移除、不做兼容映射**。`open-investigation-api` 的子集从 7 题回到 6 题、无参数；旧 `flow-watch` 题面返回 400（不在闭集），旧 `duration_seconds`/`cidrs`/`ports`/`ifname` 请求体字段因 `deny_unknown_fields` 返回 422。第三方改走管理面限时观测通道（`/api/v1/admin/agents/{agent_id}/watch-flows`）。
- **迁移**：旧报告可读；从调查词表/能力/脱敏前缀摘除；`duration/cidrs/ports/ifname` 参数移出调查
  扁平请求体；旧 `investigate topic=flow-watch` 已拒绝并提示 `command_kind=watch_flow`。

### 7.4 `process` → 事实抽取通道（FactExtraction）

- **为什么迁出**：主要产物是 `ProcessExtendedFact`（写 Atlas 进程视图，`SideEffect = atlas_extfact`），
  报告只是附带；属于资产事实抽取而不是一次性证据表。
- **命令**：`command_kind::EXTRACT_FACT = "extract_fact"`；`params`：
  `{ fact_kind: "process", max_entries?, max_seconds? }`；`fact_kind` 闭集从 `process` 起步。
- **契约与结果**：复用已有 `wist.extfact.process/v1`（`wist_contracts::extended_fact`，含
  `identity`/`executable` 必填、账号 kind 闭集与 `validate()`）；走既有 `DSNAP` 信封
  `schema=atlas.in.extfact.v1` 合并进 Atlas（见 `investigation-surfaces.md` §8）。
  **不再附带 `IVSREP` 报告**（避免同一观测产两份产物）；如需人读摘要，另开 `EvidenceTable` 题面
  或未来可选 `summary_report`（默认关）。ack 返回进程数/跳过数/预算是否截断；审计可落 `command_log`。
- **能力上报**：`FactExtractionCapabilities { fact_kinds: ["process"], privileged: bool }`（加性）。
- **权限 / 闸门**：资产/事实写权限（discovery/asset 侧，不用调查 grant）；G3 配额 + 条目/时长预算；
  值域校验由 Atlas ingest 的 `validate()` 兜底（schema/account kind/identity 不可退化）。
- **API / UI**：进程视图「刷新进程事实」（或挂在发现/按需刷新入口下）；不进调查菜单。
- **迁移**：旧 `process` 调查报告可读；从调查词表/能力/脱敏前缀摘除；`extended_fact` 契约与 Atlas
  消费不变，仅更换触发命令与去掉重复报告；旧 `investigate topic=process` 已拒绝并提示
  `command_kind=extract_fact`。

### 7.5 迁移顺序与影响面

发布顺序（遵守加性 / 向下兼容纪律）：

1. `wist-contracts` / `wist-api`：新增 command kind 常量、能力上报桶、schema 常量、证据新
   `kind`（`agent_diagnose_report` / `watch_flow_report`）——全部加性。
2. 网关 / 中心：解析新能力字段（**网关先发**）、新增各通道端点、`investigate` 词表收敛到 7 个
   `EvidenceTable` 题；旧迁移 topic 返回 `topic_moved`（或在过渡期映射）。
3. agentd：新 command handler 与能力上报；旧 `investigate` 迁移题拒绝并提示新入口
   （旧 alias 已退场）。
4. 数据面 / 证据服务：按 `report_schema` 路由新证据 kind（或过渡复用 `command_log`）；Atlas
   extfact 路径不变。
5. web / 开放面 / 文档：菜单迁移（自检/清单/流量观测/进程事实）、开放面直接移除 `flow-watch`
   （不做兼容映射）、索引与模型同步；旧 alias 与旧词表项已移除。

| 影响面 | 变更 |
| --- | --- |
| 模型 | `InvestigationSurface` 正好收敛为 7 个 `EvidenceTable`（无需删项）；为 `SelfCheck` / `WatchFlow` / `FactExtraction` 补各自模型（或复用 doctor / work.WatchFlow / extended_fact 既有定义）；`sessions`/`packages` 复用既有 discovery 模型 |
| agentd | `investigate.rs` 移除 5 题分支（保留历史读取）；新增自检/观测/事实 handler 与能力上报；脱敏策略保留旧前缀解析历史报告 |
| 网关 | `TOPICS` 收敛到 7；`LaunchInvestigationRequest` 去掉 `flow-watch` 等迁出参数；新增自检/观测/事实通道端点与能力校验 |
| 中心 | `INVESTIGATE_TOPICS` 去掉 `flow-watch`（7→6，受开放面兼容策略影响）；管理面新增自检/观测/事实入口；`AgentDataManifest` 等状态投影不变 |
| 开放面 | 仅 `flow-watch` 受影响：直接移除（7→6，不做兼容映射）；其余 6 题不变 |
| 证据服务 | 新增 `agent_diagnose_report` / `watch_flow_report` 两个 kind 及保留映射；`investigation_report` 只承载 7 个 `EvidenceTable` 报告 |
| 数据面 | 继续复用 `IVSREP` / `DSNAP` 信封，新增 payload schema 路由；`wp-rules` / `wp-infra` 按需加性更新 |
| 文档/CI | `check-investigation-surfaces.sh` 聚焦 7 题；新增各通道词表校验；更新 `open-investigation-api` / `evidence-service` / `investigation-surfaces` |

---

## 8. 决策记录（已按推荐采纳）

> 2026-12-18：D1–D10 全部按推荐值采纳；后续如需变更，在此表追加修订记录，不改已发布协议。
> 同日修订：`sessions` / `packages` **不新开**清单查询通道，并入发现/主机清单（discovery）；
> 相应移除 `inventory_query` command kind / 能力桶 / `wist.inventory.*` schema / 管理面端点。

| # | 问题 | 结论（已采纳） | 影响面 |
| --- | --- | --- | --- |
| **D1** | `diagnose` / `sessions` / `packages` / `flow-watch` / `process` 是否继续使用调查通道？ | **已定：迁出**；落点方案见 §7；调查保留 7 个 `EvidenceTable` 题面 | agentd/网关/中心/开放面/模型/文档 |
| **D2** | "只读"是否覆盖平台侧副作用？ | **不覆盖**；`SideEffect` 显式声明，`atlas_extfact` / `flow_records` 必须在题面元数据与 UI 中可见 | 轴 B |
| **D3** | 敏感度词表用 3 档还是 6 档？ | **统一为 6 档有序表**；报告头携带 `sensitivity`；旧 3 档只留历史映射 | 模型/证据服务/agentd/网关/web |
| **D4** | `judged` / `evidence_only` / `center_enriched` 如何单源？ | 题面注册表 `judgement_mode` 唯一；报告 `judged` 派生；`center_enriched` 不写边缘 verdict | 轴 C |
| **D5** | 参数是否按题强类型？ | **是**；每题独立 schema，网关/中心/开放面同一校验，拒绝跨题/未知参数 | 轴 F；网关/中心/契约 |
| **D6** | 题面注册表住哪？ | 模型定形状 + `wist-contracts` 定值（优先，改动最小）；各端只读取/生成，不手写列表；CI 对端校验 | 模型/知识库/四仓 |
| **D7** | agentd 本机报告按命令还是按题保留？ | **按 `command_id` 一份**；历史以证据库为准；报告/证据以命令为唯一边界 | agentd/证据服务 |
| **D8** | 开放面子集是否有意收窄？ | **明确声明子集**：开放面移除 `flow-watch` 后回到 6 题、无参数（**不做兼容映射**）；`logins` 是否开放列为可选后续 | 中心开放面文档/实现 |
| **D9** | 类型名是否从 `InvestigationSurface` 改 `InvestigationTopic`？ | 文档与协议统一用"题面 / topic"；模型/代码类型名保留 `InvestigationSurface` 兼容别名，后续统一重命名 | 模型/契约/文档 |
| **D10** | 节前缀例外如何处理？ | 登记在注册表 + 脱敏策略同源；不改历史 id（只增不改名） | 模型/agentd/脱敏策略 |

---

## 9. 迁移原则（不改已发布契约）

- 任何新增字段（报告 `sensitivity`、题面 `kind` 等）**加性发布**；遵守 `deny_unknown_fields` 的
  发布顺序（网关先具备解析能力，再发生产者；或先双写兼容）。
- 现有 `topic` 字符串、`report_schema`、`finding.id`、`evidence kind` 不重命名、不回填历史；
  语义变化新开 id。
- 先落"单一真源 + 轴元数据"，再谈 `diagnose` 等题面迁出/收窄通道；迁移期间两套入口可并存，
  但新入口必须按本文定义标注 `TopicKind`。

---

## 10. 关联文档

- [`investigation-migration-plan.md`](./investigation-migration-plan.md)：D1–D10 落地实施清单与发布顺序。
- [`investigation-surfaces.md`](./investigation-surfaces.md)：既有 R1/R2/R3、G1/G2/G3 与 `IVSREP`。
- [`investigation-security-surfaces.md`](./investigation-security-surfaces.md)：安全向题面与 `unknown ≠ ok`。
- [`evidence-service.md`](./evidence-service.md)：证据产物 `kind`、`sensitivity → 保留期`、删除凭证。
- [`open-investigation-api.md`](./open-investigation-api.md)：开放面请求体与子集规则。
- [`gateway-capability-contract.md`](./gateway-capability-contract.md)：G2 能力上报与指令信封。
