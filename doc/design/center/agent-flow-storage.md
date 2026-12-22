# 主机流记录的存储（`NetworkFlow` → field）

> 状态：**设计稿**（2026-11-28）。上游：
> [`wist-agentd/docs/design/host-ebpf-flow-collection.md`](../../../../wist/wist-agentd/docs/design/host-ebpf-flow-collection.md)（采集与记录契约）、
> [`wist-agentd/docs/design/host-flow-data-spec.md`](../../../../wist/wist-agentd/docs/design/host-flow-data-spec.md)（上行帧格式）、
> [`evidence-service.md`](evidence-service.md)（证据服务的边界与索引模型）、
> [`wist-atlas` 网络建模分析](../../../../wist-atlas/doc/architecture/network-modeling-analysis.md)（`DepObs` 分层纪律）。

## 1. 目的与边界

**要回答的问题**：某台主机在一段时间内**跟谁通信过**（对端 IP、端口、协议、方向、字节数、报文数），
能按主机 + 时间窗查、能按对端 IP 反查"谁连过它"。

**不在本文**：

- 采集与记录形状（`wist.host_flow/v1`）→ agentd 的两份设计文档；
- 数据面帧格式与 WPL/OML → 同上 `host-flow-data-spec.md` §2–§3；
- 拓扑推导（`DepObs` / `DepEdge` / inventory）→ atlas 的网络建模分析，本文只划"数据从哪来"。

## 2. 链路

```text
agentd（tc/eBPF）
  └─ FLOW 帧 ──► wparse tcp_1（framing=len）
                   └─ WPL agent_uplink_flow → OML（补 `cust_id`）→ sink 分组 agent-flows
                        ├─ file_json_sink      → agent-flows.jsonl（本机底账 + 对账）
                        └─（站点）证据连接器   → POST <FIELD_EVIDENCE_URL>/internal/flows
                                                     ▼
                                        evidence: pg-<cust>.flow_window（天分区）
                                                     ▼
                                        field-api 只读查询 → 「数据场」页面
                                                     ▼
                                        atlas 后台任务扫窗口 → DepObs / DepEdge（不碰 inventory）
```

**客户归属不由网关补**：数据面本来就有这条机制 —— 网关按租户绑定时把身份写进工作根
`.env` 的 `WP_GLOBAL_TAGS`（`tenant_id=…`），OML 用
`cust_id = read(tenant_id) { _ : chars("unknown") }` 取（`agent_uplink_obs_dsnap` /
`agent_uplink_ivsrep` 同一条写法），再由 `${FIELD_EVIDENCE_URL}` 直投计算区。
网关**不需要**为此新增端点、配置或转发逻辑。

未绑定租户时 `cust_id = "unknown"`，证据服务按"未登记客户"回 400 —— 这是**对的**：
流记录不能落到一个猜出来的客户名下；现场该做的是把站点绑定补上。

## 3. 决策

| # | 决定 | 为什么 |
|---|---|---|
| **D1** | 存储 = **PG 天分区表**（每客户库） | 需要幂等 upsert + 按主机/时间/对端查询 + 便宜的保留期删除；field 已有每客户 PG，不引入新的存储引擎 |
| **D2** | **不进 VictoriaMetrics** | 五元组是天然高基数（每窗每对端一条序列），进 TSDB 会炸 |
| **D3** | 原始批次**可选**落对象存储（冷备） | 可回放/可重算口径；按批落一个 ndjson 对象，**不**按窗口落对象 |
| **D4** | 落 **evidence 服务**，但**不是** `evidence_artifact` | 一产物一对象的模型（正文在 COS、索引可重建）不适合百万级小记录；`flow_window` 是同库的**运行时观测表** |
| **D5** | 客户归属由**数据面的租户绑定**带（`cust_id = read(tenant_id)`） | 这是 DSNAP / IVSREP 已经在用的机制；网关加一跳只会多一处要维护的配置 |
| **D6** | 幂等键 = 记录规范 §7 的 11 段 + `cust_id` | 重发/重放覆盖而不是追加；`seq` 不参与（传输层键） |
| **D7** | 保留期 = **按天 `DROP PARTITION`** | 流是这套体系里体量最大的数据，行级删除会拖垮 vacuum |
| **D8** | atlas 只做**下游推导** | 它的设计纪律要求 flow 先进观测层，不得直接 materialize 成 inventory |
| **D9** | 文件 sink 保留为**底账** | 直投失败时 `drop_when_error` 会丢掉那一批，本地 jsonl 是唯一可对账/补投的来源 |

**D4 的退出条件**（写下来，避免永久将就）：出现下列任一情况就拆独立 `flow` 服务——
① 单客户日增 > 2000 万行或库体积影响 evidence 的备份窗口；② 需要独立的读写扩缩容；
③ 保留期策略与证据保留期开始互相牵制。

## 4. 写契约：数据面 → `POST /internal/flows`

与 `/internal/evidence` 同一套纪律（明文内网、租户在 body 里、非 2xx 会是可见的失败），
只是**形状与落点不同**。

### 4.1 请求

```json
[
  {
    "cust_id": "c-001",
    "body": "{\"record_schema\":\"wist.host_flow/v1\",…}"
  }
]
```

- `cust_id`：OML 的 `read(tenant_id)`（租户绑定注入）。未绑定时是 `unknown` → 400；
- `body`：契约对象的 **JSON 文本**（数据面不拆字段，与事实/快照/报告同一口径）；
  手工补投时直接给对象也接受。

### 4.2 校验（evidence 侧，顺序固定）

| 检查 | 返回 |
|---|---|
| 每条都有 `cust_id`，且在本站点的 `[[storage.cell]]` 里 | 400 `flow_customer_unregistered`（部署/接入错，优先于逐条校验） |
| `body` 能解析成 `HostFlowRecord` | 400 `flow_record_invalid` + 逐条原因 |
| `record_schema == wist.host_flow/v1` | 同上（`unsupported_record_schema`） |
| 窗口自洽：`end - start == window_seconds` | 同上（`window_length_mismatch`） |
| 协议 / 方向属于闭集 | 同上（`invalid_protocol` / `invalid_direction`） |

**整批拒**，不写一半：部分写入会让"重试"变成部分覆盖，排查时对不上。

### 4.3 响应

```json
{"accepted": 128, "partitions": 0}
```

- 全成功 → **200**；校验失败 → **400** + `failures[]`；后端错 → **502**（细节只进日志）。

### 4.4 限额

| 项 | 值 |
|---|---|
| body 上限 | 4 MiB（一拍 4096 条 × ~700B ≈ 2.8 MB；留一倍余量） |
| 单次最多记录数 | 4096（超过 400，让数据面调小 `batch_size`，不悄悄截断） |

### 4.5 数据面配置

**产品种子只做两件事**（其余归站点）：

| 文件 | 内容 |
|---|---|
| `models/oml/agent_uplink/agent_uplink_flow/adm.oml` | `cust_id = read(tenant_id) { _ : chars("unknown") }`（与 `agent_uplink_obs_dsnap` / `agent_uplink_ivsrep` 同一条写法） |
| `topology/sinks/business.d/agent_flows.toml` | **只有 `file_json_sink`**（底账）。种子里不配任何 field 投递 |

**向 field 的投递归站点 infra 仓** —— 这是栈里已有的门禁
（`dev/tests/sinks-no-field-delivery.test.sh`）：种子是共享出厂配置，客户号 / field 主机 /
端口都只属于某个站点；种子一旦带上 field 投递，新站点开箱就会往**别的**站点的 field 写，
且升级时 `cp -an` 补种不会覆盖旧的 work 目录，删都删不干净。

站点侧接法（在站点 infra 仓的 sink 里）：

```toml
[[sink_group.sinks]]
name = "field-flows"
connect = "wist-field-evidence"        # 连接器定义是「能力」，产品已带
drop_when_error = true
tags = ["sink:field"]

[sink_group.sinks.params]
endpoint = "${FIELD_EVIDENCE_URL:http://host.docker.internal:18800}/internal/flows"
batch_size = 64
```

`drop_when_error = true`：流记录**不重发**（窗口事实，agentd 已经发完），rescue 堆起来
没有意义；同分组的 file sink 就是底账。

## 5. 存储：`flow_window`

### 5.1 DDL（`wist-evidence/migrations/0003_flow_window.sql`）

```sql
-- 主机流记录的**运行时观测表**（不是证据产物：一条几十字节、一天上百万条）。
-- 保留期靠分区 drop（见 5.3），幂等靠业务键 upsert（见 5.2）。
create table if not exists flow_window (
  tenant_id             text        not null,
  collector_instance_id text        not null,
  ifname                text        not null,
  direction             text        not null,   -- in | out
  protocol              text        not null,   -- 6 | 17 | 1 | 58
  srcaddr               text        not null,
  srcport               text        not null,
  dstaddr               text        not null,
  dstport               text        not null,
  icmp_type             text        not null default '',
  icmp_code             text        not null default '',
  window_start          timestamptz not null,   -- 记录里的 start（Unix 秒 → timestamptz）
  window_seconds        integer     not null,
  host_id               text        not null,
  host_name             text,
  ifindex               integer     not null,
  if_mac                text,
  local_addrs           jsonb       not null default '[]'::jsonb,
  kernel                text,
  packets               bigint      not null,
  bytes                 bigint      not null,
  wire_bytes            bigint,                 -- 当前恒 null（基线内核没有 wire_len）
  skb_count             bigint,
  gso_skb_count         bigint,
  truncated             boolean     not null default false,
  dropped               integer     not null default 0,
  partial               boolean     not null default false,
  partial_reason        text,
  coverage              text        not null,
  source                text        not null,
  capture               text        not null,
  ingested_at           timestamptz not null default now(),
  -- 幂等键：与记录规范 §7 逐段对应（icmp 用 '' 占位以参与唯一约束）
  unique (tenant_id, collector_instance_id, ifname, direction, protocol,
          srcaddr, srcport, dstaddr, dstport, icmp_type, icmp_code, window_start)
) partition by range (window_start);

-- 查询路径
create index if not exists flow_window_host_time on flow_window (tenant_id, host_id, window_start desc);
create index if not exists flow_window_src_time  on flow_window (tenant_id, srcaddr, window_start desc);
create index if not exists flow_window_dst_time  on flow_window (tenant_id, dstaddr, window_start desc);
-- 不带 host_id 的时间窗查询（页面默认那种）只有分区裁剪可用，必须补这条（0004）
create index if not exists flow_window_tenant_time on flow_window (tenant_id, window_start desc);
```

分区由写入端按 `window_start::date` **按需创建**（`create table if not exists ... partition of`），
不需要预建未来分区；保留作业只需要 drop 过期分区。

### 5.2 写入（`POST /internal/flows`，evidence 写端口）

数据面原生形状（`wist-evidence` 0.4.0 起）：

```json
[{"cust_id": "c-001", "body": "{\"record_schema\":\"wist.host_flow/v1\",…}"}]
```

`body` 是契约对象的 **JSON 文本**（数据面不拆字段）；直接给对象也接受。

- 单条 SQL 批量 upsert：
  `insert ... on conflict (...) do update set packets=excluded.packets, bytes=excluded.bytes, ...`；
- **last-write-wins**：同键同窗口的重发覆盖（不累加 —— 记录里是窗口聚合值，不是增量）；
- 响应 `{"accepted": n, "partitions": m}`；任一条约束不满足 → 400（不静默跳过）。

### 5.3 保留

- 配置 `[flow] retention_days`，默认 **30 天**（站点可覆盖，如小盘现场设 7 天）；
  `retention_days = 7` 表示保留今天及之前 6 个 UTC 日；
- 作业：启动时立即执行一次，之后每 `[flow] purge_interval_secs`（默认 3600 秒）扫描分区，
  对日期 `<= today - retention_days` 的分区执行 `drop table`（`flow_window_pYYYYMMDD` /
  `flow_nic_window_pYYYYMMDD` / `internal_flow_session_pYYYYMMDD`；分区名带日期，扫 `pg_inherits`
  即可，不需要计数）；
- 只删完整过期的历史分区，不碰当天与未来分区；删除失败只记日志，下一轮重试，不影响写入；
- 不做行级 delete、不做 `vacuum` 调优以外的动作。

## 6. 幂等与重放

| 场景 | 结果 |
|---|---|
| wparse 重试同一批 | 业务键相同 → upsert 覆盖，行数不变 |
| 从 `agent-flows.jsonl` 补投（**这里没有工具，见 §10**） | 同上 |
| agentd 重启后窗口重新开始 | `window_start` 不同 → 新行（本来也是新窗口） |
| 同一窗口被 `partial` 截断后再发一条完整窗口 | **不会发生**：一个键一个窗口一条记录（agentd 侧保证，`partial` 只是标注） |

## 7. 查询

浏览器只跟 BFF 说话；BFF 把两条查询原样代理到证据读口的 `/internal/flows`、`/internal/flows/peers`
（写在写面，读在读面 —— 两张监听不共用端口，见 `wist-evidence/src/api/mod.rs`）。

```text
GET /api/flows?host_id=&since=&until=&peer=&direction=&protocol=&limit=&cursor=
  → { rows: [{ host_id, host_name, ifname, direction, protocol, srcaddr, srcport, dstaddr, dstport,
               icmp_type, icmp_code, window_start, window_seconds, packets, bytes,
               truncated, partial, partial_reason }],
      next_cursor }
GET /api/flows/peers?addr=&since=&until=&limit=
  → { hosts: [{ host_id, host_name, flows_in, bytes_in, flows_out, bytes_out }] }
   # 「谁连过这个 IP」：对端是源（srcaddr = addr ⇒ 入站）或对端是宿
   # （dstaddr = addr ⇒ 出站），按主机汇总；按字节总和倒序
```

- 只读、无任意 SQL：筛选全部是静态语句里的可空绑定参数（`$n is null or …`），与索引列表同口径；
- `ifname` 必须回：唯一键含它（同一五元组在两块网卡上是两行），不回就是「两行一模一样、不知道为何重复」；
- ICMP / ICMPv6 的 `srcport` / `dstport` 固定是 `"0"`（没有端口），展示端要当「无端口」处理；
  `icmp_type` / `icmp_code` 随行返回（其它协议为 `null`），否则 ICMP 流量在页面上什么也看不出；
- 租户闸：`tenant` 必须是调用方集合里的一个；未登记客户回空结果（不泄露存在性），越界回 404；
- `since` / `until` 是 RFC3339，半开区间 `[since, until)`；缺省最近 1 小时，最长 31 天，超了 400
  （不悄悄截断 —— 截断会让调用方以为「就这些」）；
- 默认 `limit = 500`（页面用 100 分页），最大 5000；`cursor` 是不透明串（P0 = 十进制 offset）；
  offset 分页在**持续写入**时会重复几行（新行插在头部）：页面查询时就锁住 `since/until`，
  翻页沿用同一个窗；要彻底消除得换 keyset（`window_start` + 业务键），P1 再说；
- scope：要宽读权限（`evidence:read` / `evidence:admin`）。按类型细分的 scope
  （`evidence:read:investigation_report`）**不**隐含流量可见性 —— 对端 / 端口画像比单类证据更敏感；
- 地址类参数（`peer` / `addr`）**只校验不改写**：库里存的是采集侧写入的原始文本，
  读侧若改写写法（IPv6 大小写 / 前导零），等值比较会无缘无故不命中；
- 地址类参数（`peer` / `addr`）必须是合法 IP，否则 400 —— 不把明显写错的输入变成空结果；
- **不做实时**：数据延迟 = 数据面 batch（`batch_timeout_ms`，默认数百毫秒）+ 一次 HTTP 投递。

页面（`wist-field-web` 的「主机流量」）必须写明口径：只采一端是公网的连接，
**持续零记录是正常结果，不是采集故障**（要确认采集在跑，看主机上 agentd 的 `flows.status`）。

## 8. 失败与对账

| 失败 | 可见性 |
|---|---|
| evidence 不可达 / 5xx | wparse 记 `drop_when_error`（本批不落 rescue）+ 日志；`agent-flows.jsonl` 仍有同一批（**底账**） |
| evidence 400（未登记客户 / 字段不合法） | 同上；失败明细进 wparse 日志（`failures[]` 在响应里） |
| 数据面压根没收到帧 | agentd 侧 `flows.status`（`sent` / `filtered`） |

**对账口径**（现场排查第一条）：`agent-flows.jsonl` 的行数 vs PG 行数（按 `host_id` + 时间窗），
差值只应来自 `drop_when_error` 与保留期。

## 9. 上线顺序

1. **wist-evidence**：`0003_flow_window.sql` + `POST /internal/flows`（先 curl 灌数据即可验）；
2. **wist-field-api**：`/api/flows` 只读接口（没有写入也能先上，返回空）；
3. **wist-gateway-stack**（产品）：OML 补 `cust_id`（种子只有 file sink）；
   **站点 infra 仓**：给自己的 `agent-flows` 分组加 field sink（见 §4.5）；
4. **现场**：确认站点租户已绑定（`WP_GLOBAL_TAGS` 里有 `tenant_id`），否则 `cust_id=unknown` 会被 400。

旧数据面 / 旧 agent 不受影响：没有这个 sink 时，`agent-flows.jsonl` 照常落。

## 10. 待定

| # | 问题 | 建议 |
|---|---|---|
| 1 | 保留期默认值 | 30 天；先在 `evidence` 客户配置里留口子 |
| 2 | 是否需要 `agent-flows.jsonl` **回灌**工具 | 需要（否则 `drop_when_error` 丢的批次只能手工 SQL）；做成 `wist-evidence` 的一个 CLI 子命令 |
| 3 | 未绑定租户时怎么办 | 现状：`cust_id=unknown` → 400（可见的失败）。要不要改成"落本地待绑定"由现场决定 —— 先不做，避免流记录落到猜出来的客户名下 |
| 4 | 跨区连通 | 数据面（接入区）→ evidence（计算区）的 `FIELD_EVIDENCE_URL`：按现场走 VPN/专线，不加公网暴露 |
| 5 | 冷备（D3）要不要在 P0 做 | 建议 P1 —— 底账已经在数据面工作根的 `agent-flows.jsonl` |

## 11. 验收

- [ ] 一条 `FLOW` 帧从 agentd 出发，经 wparse 直投 evidence，能在 `flow_window` 查到同一行；
- [ ] 同一批重发 3 次，行数不变（幂等）；
- [ ] `icmp` 记录的 `srcport/dstport = '0'`，`icmp_type/code` 进库并能按类型筛；
- [ ] 保留作业 drop 掉昨天以前的分区后，查询仍正常；
- [ ] 只有主机来源时，atlas 的拒绝类视图显示"不覆盖"而不是 0；
- [ ] evidence 停掉后，`agent-flows.jsonl` 仍有数据，且对账能算出缺口；
- [ ] 站点未绑定租户时，投递被 400 拒且 `failures` 指出 `cust_id` —— 不是静默落库。
