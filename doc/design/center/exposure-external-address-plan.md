# 外部地址暴露面评估开发计划（三期）

> 状态：开发计划（2026-12-28）。
> 接口契约见 [`exposure-reachability-lighthouse.md`](./exposure-reachability-lighthouse.md) §18。
> 总目标：Center 获得客户对外 IP → Light 定时扫描外部 IP 开放端口（缓存 1 小时）→ 暴露面调查扩展探测外部 IP:端口 并用本机入站流量确认是否终止在本机。

## 总览

| 阶段 | 目标 | 主要仓 | 完成标志 |
| --- | --- | --- | --- |
| P1 Center 获得客户对外 IP | Atlas 外部地址快照经 field-api 推到 Center，Center 可解析/查看 | `wist-contracts`、`wist-atlas`、`wist-field-api`、`wist-center` | Center 管理面能读到某客户的外部地址列表；缺失/非法不报错 |
| P2 Light 定时探测开放端口 | Center 把客户外部地址随灯塔许可下发；Light 周期扫描并缓存开放端口 | `wist-center`、`wist-light-ctrl` | Light 扫描缓存有 `tenant+ip` 记录；`ProbeResult` 带 `external_targets[].scan`；旧灯塔/旧 agentd 兼容 |
| P3 扩展探测 | Light 探测外部 IP 开放端口；agentd 全端口入站观测确认归属并写入报告/扩展事实 | `wist-light-ctrl`、`wist-agentd`、`wist-atlas`、`wist-gateway-web` | 调查报告出现 `exposure.external_reachability`，确认/未确认按本机 SYN 判定；Atlas 入 v3 |

通用约束：

- 不新增 `external_exposure` 模块、不新增调查 topic；所有类型沿用 `wist-contracts/src/investigation.rs` 与 `extended_fact.rs`，报告仍属 `exposure` 题 / `wist.investigation.exposure/v1`。
- **Light 节点注册不增加能力声明**，靠字段可选（`#[serde(default)]`）+ 发布顺序兼容。
- 每阶段结束各仓跑各自门禁（`gx run lint` / `gx run test`，前端 `npm run build`），版本按仓规则升级并在 CHANGELOG 记录。
- 扫描/探测目标只能来自 Center 下发的外部地址（与任务 `tenant_id` 对应）；agentd 不能指定目标；失败/未知一律如实记录，不写「未暴露」。

---

## P1：Center 获得客户对外 IP

**范围**：Atlas 产出客户外部地址快照 → `wist-field-api` 定时推送 → Center 快照存储/解析/管理面可查。**不涉及** Light / agentd 行为变化。

### 接口与数据

复用 Center 既有快照接口，不新增 Center 写入接口：

- `PUT /api/v1/open/atlas/snapshots/external-addresses?tenant=<cust_id>`（Atlas / field-api Bearer）
- `GET /api/v1/admin/external-addresses?tenant=<cust_id>`（新增，只读；客户外部地址快照视图，不限于暴露面调查，给验收/排查用）

body schema `wist.external_addresses/v1`（详见 §18.2）：

```json
{
  "schema": "wist.external_addresses/v1",
  "observed_at": "2026-12-28T07:00:00Z",
  "addresses": [
    {
      "ip": "203.0.113.10",
      "family": "v4",
      "kind": "eip",
      "sharing": "dedicated",
      "provider": "tencentcloud",
      "external_ref": "eip-xxxx",
      "port_hints": [443, 80],
      "port_mappings": [
        { "proto": "tcp", "external_port": 443, "internal_ip": "10.0.0.5", "internal_port": 8443 }
      ]
    }
  ]
}
```

### 任务

1. **`wist/wist-contracts`**（`src/investigation.rs`）
   - 新增 `ExternalAddressSnapshot` / `ExternalAddress` / `ExternalAddressKind` / `AddressSharing` / `PortMapping` / `ExternalTargetPolicy` 与校验函数。
   - 闭集：`kind = eip|wan_ip|eni_public_ip|nat_public_ip|load_balancer_vip|unknown`；`sharing = dedicated|shared|unknown`；`family = v4`（本期仅 IPv4）。
   - 校验：schema 字面量、IPv4 合法、端口 1..=65535、数组上限；非法条目跳过并返回 warning（不因单条坏数据拒绝整份快照）。
   - 单测：合法/非法 schema、IPv6/非法 IP / 越界端口、空 addresses。
2. **`wist-atlas`**
   - 新增导出接口（复用既有 atlas 导出鉴权与租户解析）：`GET /api/export/external-addresses?tenant=<cust_id>`。
   - 数据来源：`public_address` + 当前未封口 `public_address_binding`（`validity.valid_to IS NULL` 且 `stale_at IS NULL`）。
   - `observed_at` 取所导出地址的最新 `last_inventory_at`（无地址时取当前时刻，秒精度 UTC）；地址按 `ip` 数值升序输出，保证重复导出稳定（避免快照 ETag 抖动）。
   - 字段映射：`address_kind` → `kind`；`sharing` 推断：`eip/wan_ip/eni_public_ip` 且单一主机/ENI 绑定 → `dedicated`，`nat_public_ip` / `load_balancer_vip` 或多绑定 → `shared`，无法判断 → `unknown`；`provider` / `external_ref` 来自现有列；`port_mappings` 从 LB listener / NAT 规则可得时输出，否则省略。
   - 同 IP 多条记录按 `ip` 去重合并：`external_ref` 按 `(external_ref, id)` 字典序取首条；`sharing` 取更保守的 `shared`；`port_hints` 取并集升序；`port_mappings` 去重后按 `(proto, external_port, internal_ip, internal_port)` 排序。
   - 单测 + OpenAPI / 文档更新。
3. **`wist/wist-field-api`**
   - `src/config.rs`：`DistributionSource` 增加 `ExternalAddresses`（`as_str = "external-addresses"`，`atlas_path = "/api/export/external-addresses"`）。
   - `src/distribution.rs`：按既有「按客户拉取 atlas 导出 → PUT 到 Center 快照」路径分发，无需新增鉴权模型。
   - `distribution.example.toml` / README 增加 `source = "external-addresses"`、`kind = "external-addresses"` 示例；补 contract 测试。
4. **`wist/wist-center`**
   - 新增快照读取模块（可放 `src/infra/external_addresses.rs`，复用 `artifact_dir/atlas-snapshots/<tenant>/external-addresses.snapshot` 路径与 `ExternalAddressSnapshot` 校验）。
   - 缺失 / 解析失败 / schema 不符：返回空列表 + 可读 warning，不 500、不阻断调查。
   - 新增管理面只读接口 `GET /api/v1/admin/external-addresses?tenant=...`（客户外部地址资产视图，不挂在 `exposure` 下），返回：原始 `received_at` / `observed_at` / 解析后的 `addresses` / `warnings` / `errors`。注册路由与 OpenAPI（`interface_specs.rs`）。
   - 配置留口（P2 用）：`[light]` 下增加外部探测策略默认值（`external_scan_ttl_seconds=3600`、`external_max_addresses=16`、`external_max_ports_per_address=64`、`external_max_targets=256`、`external_port_scan_enabled=true`，带 clamp/默认值测试）；与既有 `light.max_targets`（agentd 发现端口目标上限）区分命名。下发时映射到 `external_target_policy`：`scan_ttl_seconds` / `max_addresses` / `max_ports_per_address` / `max_external_targets` / `port_scan_enabled`。
   - 单测：合法快照、缺失快照、坏 JSON、坏 schema、超限截断/警告。
5. **部署配置（栈仓）**
   - `wist-field-stack` 的 distribution 配置增加 `external-addresses` target；中心无需新配置即可接收（复用快照路径）。
   - dev 联调：手动触发 field-api 分发，检查 Center 落盘与 admin 接口。

### 验收

- Atlas 导出接口对测试租户返回至少一条公网地址；Center `GET /api/v1/admin/external-addresses` 返回同样列表与 `observed_at`。
- 快照缺失 / 坏 JSON / 错 schema 时 Center 返回空列表 + warning，调查接口不受影响。
- 原有 `secure-access-units` / `ztna-asset-model` 分发回归通过。
- 本阶段不改变灯塔许可、agentd 报告与 UI（旧行为完全不变）。

---

## P2：Light 定时探测开放端口

**范围**：Center 把客户外部地址随灯塔许可下发给 `internet` 灯塔；Light 维护已知外部地址注册表，周期扫描开放端口并按 `tenant+ip` 缓存（TTL 1 小时）；`ProbeResult.external_targets[]` 先带扫描信息（`results` 留待 P3）。**本阶段不做外部目标探测**，agentd 不改变报告。

### 接口与数据

`GET /api/v1/gateway/lighthouse/tasks?lighthouse_id=…` 的 `tasks[]` 新增（仅 `kind=internet`，空时省略）：

```json
{
  "external_addresses": [ /* 同 P1 addresses[]，按策略截断 */ ],
  "external_target_policy": {
    "scan_ttl_seconds": 3600,
    "max_addresses": 16,
    "max_ports_per_address": 64,
    "max_external_targets": 256,
    "port_scan_enabled": true
  }
}
```

`POST /api/v1/agent/probe-tasks:claim` 响应 `ProbeResult` 新增可选：

```json
{
  "external_targets": [
    {
      "ip": "203.0.113.10",
      "family": "v4",
      "kind": "eip",
      "sharing": "dedicated",
      "provider": "tencentcloud",
      "external_ref": "eip-xxxx",
      "port_source": "scan_fresh",
      "scan": {
        "state": "scanned",
        "scanned_at": "2026-12-28T07:40:00Z",
        "expires_at": "2026-12-28T08:40:00Z",
        "open_ports_count": 3,
        "truncated": false,
        "detail": ""
      },
      "results": []
    }
  ]
}
```

### 任务

1. **`wist/wist-center`**
   - `LighthouseTask`（`src/infra/lighthouse.rs`）新增 `external_addresses: Vec<ExternalAddress>`、`external_target_policy: Option<ExternalTargetPolicy>`（`#[serde(default)]`）。
   - `resolve_light_probe`（`src/api/agent_investigations.rs`）：
     - 读取绑定客户的 `external-addresses` 快照；校验后按 `[light]` 策略截断（地址数 / 每地址端口提示数）；去重；
     - **仅对 `kind = Internet` 的灯塔任务写入**；`internal` 灯塔不写；
     - 无快照 / 无有效地址 → 两字段均省略（保证旧 light 的 `PulledTask(deny_unknown_fields)` 不受影响）。
   - `task_view`（`src/api/lighthouse.rs`）：序列化时 `skip_serializing_if` 空/None；管理面板视图展示外部地址数量与是否截断。
   - `pg_store.rs` + `docker/initdb/01_schema.sql`：`lighthouse_tasks` 增加列 `external_addresses JSONB NOT NULL DEFAULT '[]'::jsonb`、`external_target_policy JSONB`，带启动幂等 `ALTER TABLE ... ADD COLUMN IF NOT EXISTS`；insert/select/row decode 同步。
   - 单测：仅 internet 灯塔带字段；空快照不输出字段；截断上限；旧任务反序列化默认空。
2. **`wist-light-ctrl`**
   - `model.rs`：
     - `PulledTask` 增加可选 `external_addresses` / `external_target_policy`（`#[serde(default)]`）；
     - 新增 `ExternalAddress` / `ExternalTargetPolicy` / `PortMapping` / `ExternalTarget` / `ExternalScan` 等镜像类型（与 §18 同形状）；
     - `ProbeResult` 增加 `external_targets: Vec<ExternalTarget>`（`#[serde(default, skip_serializing_if = "Vec::is_empty")]`）。
   - `store.rs`（任务账本）：`TaskRecord` 保存 `external_addresses` / `external_target_policy`；PG 表加对应列（幂等迁移），内存账本自动兼容。
   - 新增外部扫描模块（内部模块，例如 `external_scan.rs`；契约类型仍复用 investigation 语义）：
     - 地址注册表：从拉取到的任务中提取 `tenant_id + addresses`，记录 `last_seen`（同一地址去重合并更保守的 `sharing`）；
     - 端口候选：`[external_scan]` 配置（`ports`/`profile`、`concurrency`、`connect_timeout_ms`、`max_ports_per_address`、`interval_seconds`）；默认有界常见端口集，全端口扫描需显式配置；不设 `enabled` 开关——是否扫描由 Center 下发的 `external_target_policy.port_scan_enabled` 决定；
     - 缓存：key = `tenant + ip`，TTL 读任务策略 `scan_ttl_seconds`（默认 3600），记录 `state(cache_hit|scanned|partial|failed)`、`scanned_at`、`expires_at`、`open_ports`、`truncated`、`detail`；
     - 定时任务：`interval_seconds` 周期扫描注册表中缓存过期/缺失的地址；扫描仅针对仍处于授权窗口（`last_seen` 在 TTL 内 / 活跃任务携带）的地址，过期自动清理；
     - claim 时按顺序决定端口来源（每个地址只取单一来源，闭集 `atlas_hint | scan_cache | scan_fresh`）：
       1. `port_scan_enabled=false`：用 `port_hints`（去重、按 `max_ports_per_address` 截断）→ `port_source=atlas_hint`，省略 `scan`；`port_hints` 为空则该地址不进入 `external_targets`（不猜端口）；
       2. 未过期缓存 → `port_source=scan_cache`；
       3. 否则触发同步有界扫描（超时记 `partial`/`failed`，不阻塞超时上限）→ `port_source=scan_fresh`；
       结果填入 `ProbeResult.external_targets[].scan`（`atlas_hint` 无 `scan`），`results` 暂为空。
   - `config.rs`：新增 `ExternalScanConfig`（无 `enabled` 开关；只有端口集/并发/超时/周期配置），含配置解析测试；测试用小端口集 + loopback/注入扫描器避免真实外网扫描。
   - `api.rs`：只读运维接口增加 `GET /api/v1/admin/external-scan`（需要 admin bearer，返回缓存摘要，用于验收；不含 token）。
   - 单测：拉取任务解析（含/不含新字段）、缓存命中/过期、hints 优先规则、截断、扫描失败不 panic、旧任务兼容。
3. **部署配置（`wist-light-stack` / `wist-gateway-stack`）**
   - `[external_scan]` 配置项与默认端口配置示例；确认 internet 灯塔启用、办公灯塔不接收外部地址。
   - 发布顺序：**先升级 `wist-light-ctrl`（能解码新字段并忽略缺失）→ 再升级 Center（开始下发 `external_addresses`）**；未升级的旧 light 会因 `PulledTask(deny_unknown_fields)` 拒收，因此必须先完成灯塔升级。

### 验收

- 某客户 Center 快照有外部 IP，发起 exposure 调查后：
  - `GET /api/v1/admin/lighthouse/tasks` 显示该任务带外部地址；拉取响应仅 internet 灯塔出现这两个字段；
  - Light 日志/`GET /api/v1/admin/external-scan` 出现对应 IP 的扫描记录与开放端口；1 小时内再次 claim 命中缓存（`port_source=scan_cache`）；
  - 扫描 `partial`/`failed` 时 `scan.state` 如实标记、`truncated` 显式；不写成「未暴露」。
- 无外部地址快照时，任务载荷与旧版本完全一致；`internal` 灯塔载荷不含新字段。
- 旧 agentd 忽略 `ProbeResult.external_targets`；旧 light 兼容性由发布顺序保证（测试：旧 payload 反序列化 + 新 payload 被旧 `deny_unknown_fields` 拒收的边界用例保留）。

---

## P3：扩展探测

**范围**：Light 对扫描出的外部 IP:端口发起 TCP 握手探测并返回逐目标结果；agentd 全端口入站 SYN 观测匹配归属，生成 `exposure.external_reachability` 报告节与 `wist.extfact.exposure/v3`；Atlas 入库/展示，`wist-gateway-web` 渲染中英标签。

### 接口与数据

`ProbeResult.external_targets[].results[]` 填充（详见 §18.4）：

```json
{
  "proto": "tcp",
  "family": "v4",
  "port": 443,
  "outcome": "reachable",
  "latency_ms": 3,
  "detail": null,
  "started_at": "2026-12-28T07:42:55.120Z",
  "finished_at": "2026-12-28T07:42:55.123Z"
}
```

agentd 报告新增可选 finding `exposure.external_reachability`（同 `exposure` 题 / `wist.investigation.exposure/v1`），
扩展事实 `wist.extfact.exposure/v3` 增加 `external_reachability[]`。

### 任务

1. **`wist/wist-contracts`**
   - `extended_fact.rs`：新增 `EXTFACT_EXPOSURE_SCHEMA_V3`，`ExposureExtendedFact` 增加 `external_reachability: Vec<ExposureExternalReachabilityFact>`（`#[serde(default, skip_serializing_if = "Vec::is_empty")]`）；`validate()` 对 v3 校验 schema/topic/闭集（`kind` / `sharing` / `outcome` / `terminated_at_host` / `port_source` / `scan_state` / 端口范围 / IPv4）。
   - 兼容：消费方（Atlas）接受 v1/v2/v3；`ExposureExtendedFact` 自身版本闸门改为 v3（与新事件一致）；更新测试与 mutation 用例。
   - `investigation.rs`：补充外部目标报告相关的常量/闭集（`EXTERNAL_PORT_SOURCES`、`EXTERNAL_SCAN_STATES`、`EXTERNAL_TERMINATED_AT_HOST` 等），供 agentd 产出与消费方校验共用。
2. **`wist/wist-light-ctrl`**
   - `probe.rs` / `service.rs`：
     - 在既有 `probe_targets(observed_ip, &targets, timeout)` 之外，对 `ProbeResult` 中的外部地址扫描出的开放端口执行 TCP 握手即断探测；每目标记录 `started_at` / `finished_at` / `outcome` / `latency_ms` / `detail`；
     - 预算：外部目标总数受 `external_target_policy.max_external_targets` 与本地安全上限约束；与既有发现端口探测共享单任务并发 / 限流；超额截断在 `scan.truncated` / `detail` 显式体现；
     - 无外部地址或无开放端口：`external_targets` 省略或 `results=[]`（保留 `scan` 说明），不伪造结果；
     - 幂等：外部结果与既有结果一起进 `TaskRecord.result`，重复 claim 返回同一份。
   - 单测：外部目标探测结果、逐目标时间窗、预算截断、旧任务无 external_targets 不受影响。
3. **`wist-agentd`**
   - `investigate_inbound.rs`：观测模式从「指定端口集合」扩展为「全部 TCP 目的端口」（用于捕获端口映射后的本地端口）；仍只读 IPv4/TCP 头、非本机源、本机目的、去重封顶；`parse_inbound_syn` 增加 watch-all 用例。
   - `investigate_reachability.rs`：
     - 解析 `LightProbeResult.external_targets`（可选，缺省空）；
     - 与 `started_at/finished_at` 时间窗匹配本机入站 SYN：优先匹配 `port_mappings.internal_port`（若有）；窗口内唯一匹配即 `terminated_at_host=confirmed`（判定不看 `sharing`），有歧义/无匹配保持 `unconfirmed`；观测不可用写 `local_inbound=unavailable`；`sharing=shared` 时照实标记且不推断该 IP 独占属于本机；
     - 生成 finding `exposure.external_reachability`：逐行 `label = tcp/v4/<ip>:<port>`、`value = outcome`，`note` 含 `external_ip / external_port / external_kind / external_sharing / local_port / terminated_at_host / local_inbound / port_source / scan_state / scanned_at / scan_expires_at / vantage / vantage_kind / lighthouse_id / observed_source_ip / latency_ms`（`note_en` 同步）；
     - `detail` / `detail_en`：中文+英文结论，明确「可访问不等于终止在本机」；`judged=false`；`limits` / `limits_en` 增加非完备性说明（有界端口集、扫描缓存 TTL、外部 IP 列表可能不全、端口映射未知）；
     - 大报告保护：外部目标行数超过阈值时按现有 `COMPACT_PORT_SUMMARY_THRESHOLD` 策略追加紧凑摘要，确保 64 KiB 上行上限下仍保留完整计数/截断信息。
   - `investigate.rs`：`exposure` 调查汇总外部 findings；扩展事实草稿传入 external facts。
   - `exposure_extended_fact.rs`：产出 `wist.extfact.exposure/v3`，填 `external_reachability[]`。
   - 报告 `redaction-policy.toml`：仅新增 note token（`row_keys` 不变，finding id 前缀 `exposure.` 已允许）；补 `investigate_safety` / 报告脱敏测试。
   - 单测：有/无 externals、reachable+SYN 确认、reachable 无 SYN、observer 不可用、共享地址、端口映射、截断、中英字段、v3 扩展事实。
4. **`wist-atlas`**
   - `atlas-wist-ingest`（`extfact.rs`）：接受 `wist.extfact.exposure/v3`（兼容 v1/v2）；新增 `external_reachability` 解析与校验。
   - 存储迁移 `0036`（`0035_load_balancer.sql` 已占用）：`host_exposure_extended_fact` 新增 `external_reachability JSONB NOT NULL DEFAULT '[]'::jsonb`；主机拓扑视图 `GET /api/topology/host/{id}` 的 `exposureFact` 输出；OpenAPI `HostExposureFactDoc` 更新。
   - 单测：v1/v2/v3 往返、未知闭集拒绝、旧数据默认空。
5. **`wist-gateway-web`**
   - `src/lib/investigationReport.ts`：补充新 note token 的中英标签与展示（`external_ip`、`external_port`、`local_port`、`external_kind`、`external_sharing`、`port_source`、`scan_state`、`scanned_at`、`scan_expires_at` 等）；`exposure.external_reachability` 节按证据表渲染（不是安全判定）。
   - `SubsystemAgentInvestigationsPage.tsx`：确认外部地址节可见、中英切换正常。
   - `npm run build` 通过。
6. **发布顺序（P3）**
   - `wist-contracts`（先发 v3 类型）→ `wist-atlas`（先能收 v3，避免 agentd 先发被拒）→ `wist-light-ctrl`（外部目标探测）→ `wist-agentd`（消费 + 报告/扩展事实 v3）→ `wist-gateway-web`（渲染）。
   - 旧 agentd 对 `ProbeResult` 无 `deny_unknown_fields`，可忽略 `external_targets`；新 agentd 遇旧灯塔（无 `external_targets`）按「未执行外部地址实测」处理，不写未暴露。
   - Center 无新字段（P2 已完成策略下发）。

### 验收

- dev 端到端（受控主机 + 已知开放端口 / 端口映射）：
  - 调查报告中出现 `exposure.external_reachability`，逐行 `tcp/v4/<ip>:<port>`；命中本机入站 SYN 的目标 `terminated_at_host=confirmed` 且 `local_port` 正确；
  - 外部 IP 可访问但本机无 SYN：`terminated_at_host=unconfirmed`，detail 说明可能是客户其他主机 / LB / 反代 / NAT；
  - 观测不可用（非 root / 非 Linux）：`local_inbound=unavailable`，保持 `unconfirmed`；
  - 无外部地址 / 扫描失败：不出现伪造的暴露结论，记为 `unknown` 或省略节。
- `wist.extfact.exposure/v3` 入库 Atlas，`GET /api/topology/host/{id}` 可见 `external_reachability`；v1/v2 历史仍可读。
- 网关 web 中英界面正确显示外部地址节与 note token 标签。
- 负向：共享 NAT / LB 地址标记 `shared` 且不声称独占归属；截断显式；>64KiB 退化后仍保留摘要与 `rows_omitted`。
- 各仓门禁通过：`wist-agentd` `gx run lint/test`（注意并行端口测试 flaky 用 `--test-threads=1` 复跑确认）、`wist-center`、`wist-light-ctrl`、`wist-field-api`、`wist-atlas` 各自测试、`wist-gateway-web` `npm run build`。

---

## 依赖与风险

- **Atlas 推送链路**：P1 依赖 `wist-field-api` 分发任务与栈配置；若现场未启用分发，Center 只能拿到空快照（功能降级为无外部地址，不报错）。
- **Light 获取外部地址**：P2 复用 Center 下发的灯塔许可携带外部地址（无新中心→灯塔接口）；因此只有存在调查任务时 Light 才获知地址。若后续需要「无任务也常扫」，再评估增加独立地址同步接口（本期不做）。
- **扫描副作用与预算**：Light 对外部 IP 做端口扫描属于主动探测；必须严格限定时长、并发、端口集合与地址范围，默认有界常见端口集；生产开启前在栈配置中显式确认。
- **同步/时钟**：agentd 与灯塔的 `started_at`/`finished_at` 匹配依赖双方时钟近似一致（NTP）；时钟偏差导致无法确认时保持 `unconfirmed`，不误判 `confirmed`。
- **旧版本拒收**：`PulledTask` 是 `deny_unknown_fields`，Center 必须等 Light 升级后再开始下发 `external_addresses`；验收时保留旧 payload / 新 payload 兼容测试。
- **报告体积**：外部目标行数可能很多，必须复用现有 `MAX_UPLINK_BODY_BYTES` 退化链（去 rows / 紧凑摘要），避免再次触发数据面大帧问题（参见 0.87.1 修复）。
- **`external_reachability` 扩展事实版本门**：v2→v3 是 schema 版本闸门；Atlas 必须先支持 v3，旧 v1/v2 仍保留读取。
