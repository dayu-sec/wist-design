# 开放面：第三方调查 API

第三方系统按「客户 + 主机 IP」发起一次只读调查，报告落在 `wist-field` 证据库。
中心只负责**下发**与**任务状态**，不代理报告正文。

## 1. 面与鉴权

- **独立 listener**：`server.open_addr`（env `WARP_INSIGHT_CENTER_OPEN_ADDR`），
  只挂 `/api/v1/open/**` + `/api/v1/version`。
- 不配 = 不启动；配了要求 `[credentials].enabled = true`，且不得与网关面 / 管理面同端口。
- 单 listener（未拆面）模式**不**暴露开放面：第三方入口必须独立端口 + 独立白名单。
- TLS：server-only（不校客户端证书）——外部系统没有、也不应该拿网关 mTLS 证书。
- 身份：`wist-cred` Bearer token，`audience = wist-center`，`roles = ["investigation:run"]`。
- 对象级授权：`resources.agents` / `resources.gateways`，任一命中即放行；
  **空集合 = 无权限**（不是全量）。`resources` 缺失时同样是拒绝。

## 2. 端点

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/v1/open/capabilities` | 平台题面闭集（全局） |
| GET | `/api/v1/open/investigation-grants?customer_id=&host_ip=` | 按客户 + IP 转述授权/能力 |
| POST | `/api/v1/open/investigations` | 下发一次调查 |
| GET | `/api/v1/open/investigations/{command_id}` | 任务状态 |
| GET | `/api/v1/open/openapi.json` | 公开 spec（无需令牌） |
| GET | `/api/v1/admin/open-api` | 管理面：回环探活 + spec（控制台用） |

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

设计上的硬约束：

- **没有** `target` 包装、**没有** `agent_id` 二选一、**没有**题面参数 map。
  能通过 schema 的报文就是能执行的报文；`{}` / 缺字段 / 多字段都过不了校验。
- `additionalProperties: false` 与服务端 `deny_unknown_fields` 对齐；`path` 同样被拒（422）。
- 同一客户 + IP 命中多台 Agent → `409 investigation_agent_ambiguous`。
- 该客户下没有这台机器 → `404 agent_not_found`；命中但不在凭据范围 → `403 investigation_scope_denied`。
- `Idempotency-Key` 必填：同 key 同参返回原 `command_id`；异参 → `409 command_idempotency_conflict`。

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

- `target`：中心命令队列的下发回执；
- `task`：网关每 60s 上报的执行状态（`queued` / `claimed` / `acked` / `expired` / `superseded`）；
  `null` = 还没上报，不等于没下发；
- `evidence`：报告正文在 `wist-field` 的定位键。

不在凭据范围内或命令不存在统一 `404 command_not_found`（不区分「不存在」与「无权」，避免探测）。

## 6. 错误码

| 状态 | code | 场景 |
|---|---|---|
| 400 | `command_payload_invalid` | 题面不合法 |
| 401 | `missing_open_bearer_token` / `invalid_open_bearer_token` | 令牌缺失 / 无效 |
| 403 | `investigation_role_required` / `investigation_scope_denied` | 角色不足 / 匹配到的 Agent 都不在 `resources` |
| 404 | `agent_not_found` / `command_not_found` | 目标不存在 |
| 409 | `investigation_agent_ambiguous` / `command_idempotency_conflict` | 歧义 / 幂等冲突 |
| 422 | （提取器形状错误） | 缺字段 / 多字段 / 类型不对 |
| 503 | `open_api_disabled` / `command_store_unavailable` | 没有验证器 / 命令队列不可用 |

## 7. 控制台

页面 **接口可用性**（`/interfaces`）读 `GET /api/v1/admin/open-api`：
中心自己回环探活 listener 与调查路由，并返回同一份 OpenAPI 3.1 文档。
页面不维护第二份路径表；探活是回环发起的，不依赖浏览器能直连开放面。

## 8. 兼容性

- 未配置 `open_addr` 时行为不变。
- 新增字段（`AgentDataManifest.investigation_granted` / `investigation_capabilities`）是加性的：
  旧中心忽略；旧网关不报时 `grant_reported=false`，中心不把「没上报」当成「全关」。
