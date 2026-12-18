# 开放面：第三方调查 API

第三方系统按「客户 + 主机 IP」发起一次只读调查，报告落在 `wist-field` 证据库。
中心只负责**下发**与**任务状态**，不代理报告正文。

## 1. 面与鉴权

- **独立 listener**：`server.open_addr`（env `WARP_INSIGHT_CENTER_OPEN_ADDR`），
  只挂 `/api/v1/open/**` + `/api/v1/version`。
- 不配 = 不启动；配了要求 `[credentials].enabled = true`，且不得与网关面 / 管理面同端口。
- 单 listener（未拆面）模式**不**暴露开放面：第三方入口必须独立端口 + 独立白名单。
- TLS：server-only（不校客户端证书）——外部系统没有、也不应该拿网关 mTLS 证书。
- CORS：`/api/v1/open/**` 统一答 `Access-Control-Allow-Origin: *`，预检 `OPTIONS` 直接 `204`
  （不鉴权、不落 `405`），`Allow-Headers` 为 `authorization, content-type, idempotency-key`。
  目的是让控制台能在页面里直接调；管理面 / 网关面**不带**这组头。
  `*` 而非白名单：开放面的身份全在 `Authorization` 头里（无 cookie / 无客户端证书），
  浏览器不会替第三方自动带上；收窄请用角色，不要指望 CORS。
- 身份：`wist-cred` Bearer token，`audience = wist-center`，`roles = ["api"]`（旧名 `investigation:run` 兼容期仍收）。
- 对象级授权：**本期不做**（2026-12-10 决定）。令牌上的 `resources` 会原样传上来，但**不参与判定** ——
  带 `api` 角色即全量（能查全机队）。要收窄只能**不给 `api` 角色**。
  历史口径是「`resources.agents` / `resources.gateways` 命中即放行，空集合 = 无权限」；现场按「角色 = 权限」
  发放令牌时会出现角色对但所有寻址类接口 403 的静默锁死，故去掉。

## 2. 端点

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/v1/open/capabilities` | 平台题面闭集（全局） |
| GET | `/api/v1/open/agents?customer_id=&gateway_id=&limit=` | 发现：列出可见 Agent（已归档网关不在结果里；`limit` 默认 200 / 上限 1000，`truncated` 标出截断） |
| GET | `/api/v1/open/investigation-grants?customer_id=&host_ip=` | 按客户 + IP 转述授权/能力 |
| POST | `/api/v1/open/investigations` | 下发一次调查；`?dry_run=true` 只校验、不入队 |
| GET | `/api/v1/open/investigations/{command_id}` | 任务状态 |
| GET | `/api/v1/open/openapi.json` | 公开 spec（无需令牌） |
| GET | `/api/v1/admin/open-api` | 管理面：回环探活 + spec（控制台用） |
| POST | `/api/v1/admin/open-api/exe` | 管理面：拿一把 `api` 令牌**回环**真调一次（控制台「执行」用） |

## 3. 下发请求体（只有一个形状）

```json
{
  "customer_id": "c-001",
  "host_ip": "192.168.1.5",
  "topic": "disk",
  "external_ref": "case-2026-0001"
}
```

| 字段 | 必填 | 说明 |
|---|---|---|
| `customer_id` | 是 | 客户 id，与网关绑定一致（租户隔离） |
| `host_ip` | 是 | agent 上报的地址之一（`en0 192.168.1.5/24` 会剥网卡名与前缀后比较） |
| `topic` | 是 | 闭集：`disk` / `load` / `accounts` / `persistence` / `exposure` / `telemetry-health` |
| `external_ref` | 否 | 调用方工单号，≤200 字符，纯审计，不随 wire 下发 |

> 开放面是调查通道的**有意子集**（6 个无参数 `EvidenceTable` 题面）：
> `flow-watch` 已迁出到独立限时观测通道（管理面 `/api/v1/admin/agents/{agent_id}/watch-flows`），
> 开放面直接移除、不做兼容映射（旧题面 400，旧参数 422）；`logins` 保留给管理面。

设计上的硬约束：

- **没有** `target` 包装、**没有** `agent_id` 二选一、**没有**题面参数 map。
  能通过 schema 的报文就是能执行的报文；`{}` / 缺字段 / 多字段都过不了校验。
- `additionalProperties: false` 与服务端 `deny_unknown_fields` 对齐；`path` 同样被拒（422）。
- 同一客户 + IP 命中多台 Agent → `409 investigation_agent_ambiguous`。
- 该客户下没有这台机器 → `404 agent_not_found`（本期无对象级授权，不存在就是不存在）。
- `Idempotency-Key` 必填：同 key 同参返回原 `command_id`；异参 → `409 command_idempotency_conflict`。

### dry_run

`POST /api/v1/open/investigations?dry_run=true` 走同一套鉴权、幂等键、题面、寻址与 gwlinkd
版本判定，但**不写命令、不入队**。成功返回 `202`：

```json
{
  "dry_run": true,
  "agent_id": "agent-…",
  "gateway_id": "gw-…",
  "topic": "disk",
  "external_ref": null,
  "state": "validated",
  "target": { "type": "gateway", "ids": ["gw-…"] }
}
```

它刻意**不带** `command_id` / `evidence`——那会让调用方把自检结果当成一条真的任务。
能过 dry_run 的报文就是能真正下发的报文；控制台「执行自检」用它覆盖写路径。

> ⚠ 兼容性：`dry_run` 是**本版新增**的查询参数。旧中心会忽略未知查询参数并**真的下发**。
> 调用方应先从 `GET /api/v1/open/openapi.json` 确认 spec 里有 `dry_run` 再使用。

按 `agent_id` 下发是内部动作，走管理面：
`POST /api/v1/admin/gateways/{gateway_id}/agents/{agent_id}/investigations`（路径参数天然唯一）。

## 4. 授权查询

`/investigation-grants` 把网关上报的两个集合分开转述，并给出交集：

| 字段 | 含义 |
|---|---|
| `granted_topics` | 网关判的授权（上界 ∩ 本机 grant） |
| `capabilities` | agentd 自报的能力面 |
| `usable_topics` | 两者交集 —— 调用方只该看这个 |
| `grant_reported` | `false` = 旧网关还没上报，**不是全关** |

## 5. 结果与状态

下发成功返回 `202`：

```json
{
  "command_id": "cmd-…",
  "agent_id": "agent-…",
  "gateway_id": "gw-…",
  "topic": "disk",
  "external_ref": "case-2026-0001",
  "state": "queued",
  "target": { "type": "gateway", "ids": ["gw-…"] },
  "evidence": { "service": "wist-field", "cmd_id": "cmd-…" }
}
```

`GET /investigations/{command_id}` 分开呈现：

> ⚠ 本接口**不做归属校验**（2026-12-10 决定）：不比对令牌 `subject` 与命令的 `created_by`，
> 也不看 `resources` —— 拿到 `api` 角色且知道 `command_id` 就能读。
> 这是现场「先全开放」的选择；要恢复隔离只改这一个 handler（不一致一律 `404`）。
> 另：现场凭据的 `subject` 目前全是 `default`，所以**基于 subject 的隔离在当前签发习惯下无效**。

- `target`：中心命令队列的下发回执；
- `task`：网关每 60s 上报的执行状态（`queued` / `claimed` / `acked` / `expired` / `superseded`）；
  `null` = 还没上报，不等于没下发；
- `evidence`：报告正文在 `wist-field` 的定位键。

命令不存在统一 `404 command_not_found`（本期无对象级授权，不存在就是不存在）。

## 6. 错误码

| 状态 | code | 场景 |
|---|---|---|
| 400 | `command_payload_invalid` | 题面不合法 |
| 401 | `missing_open_bearer_token` / `invalid_open_bearer_token` | 令牌缺失 / 无效 |
| 403 | `investigation_role_required` | 令牌没有 `api` 角色（**唯一**的 403 原因；`investigation_scope_denied` 自 0.42 起不再返回） |
| 404 | `agent_not_found` / `command_not_found` | 目标不存在 |
| 409 | `investigation_agent_ambiguous` / `command_idempotency_conflict` | 歧义 / 幂等冲突 |
| 422 | （提取器形状错误） | 缺字段 / 多字段 / 类型不对 |
| 503 | `open_api_disabled` / `command_store_unavailable` | 没有验证器 / 命令队列不可用 |

## 7. 控制台

页面 **接口可用性**（`/interfaces`）读 `GET /api/v1/admin/open-api`：
中心自己回环探活 listener 与调查路由，并返回同一份 OpenAPI 3.1 文档。
页面不维护第二份路径表；探活是回环发起的，不依赖浏览器能直连开放面。

「接口状态」有三条探活：

- **listener**：`GET /api/v1/version`，期望 `200`；
- **调查路由**：不带令牌打 `/api/v1/open/investigations/probe`，期望 `401 missing_open_bearer_token`；
- **对外 TLS**：按 `server.open_public_url` 的主机名做 SNI、用系统信任链校验证书，
  并读叶证书的 subject / issuer / 到期时间；30 天内到期标「将到期」。
  对外地址是 `http://`、或 listener 未启用 TLS（TLS 在 LB 终止）时明确报出来。

「执行自检」由页面把令牌交给管理面 `POST /api/v1/admin/open-api/exe`，中心在本机回环真调一次，
逐条返回：题面清单、Agent 清单、按客户+IP 查授权、**写路径 dry_run（`202`，不入队）**、
不存在的命令（`404`）、不带令牌基线（`401`）。为什么不是浏览器直连：开放面绑内网 IP +
独立端口（3104），员工电脑根本连不到（入站白名单只放行少量端口），而中心自己一定连得到本机
listener。该端点**只收令牌**，调哪几条写死在中心里，调用方给不了 URL / 方法，因此不是
“能替任何人打任意路径”的通用代理。令牌只进请求头，不进日志、不回显。

## 8. 兼容性

- 未配置 `open_addr` 时行为不变。
- 新增字段（`AgentDataManifest.investigation_granted` / `investigation_capabilities`）是加性的：
  旧中心忽略；旧网关不报时 `grant_reported=false`，中心不把「没上报」当成「全关」。
