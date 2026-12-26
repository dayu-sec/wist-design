# 主机流量拓扑图（host_flow + atlas 拓扑）

> 状态：**需求 + 设计稿**（2026-12-16）。面向实现 session。
>
> 上游：[`agent-flow-storage.md`](./agent-flow-storage.md)（流记录存储与 field 链路）、
> [`../../../../wist/wist-agentd/docs/design/host-ebpf-flow-collection.md`](../../../../wist/wist-agentd/docs/design/host-ebpf-flow-collection.md)（采集与 v1 语义、v2 预留 `instigated_by` / `tcp_flags`）、
> [`../../../../wist/wist-agentd/docs/design/host-flow-data-spec.md`](../../../../wist/wist-agentd/docs/design/host-flow-data-spec.md)（记录字段）。
>
> 相关代码：
> `wist-field-web/src/pages/FlowsPage.tsx`、`LiveFlowsPage.tsx`、`NetworkPage.tsx`、`TopologyPage.tsx`、
> `wist-field-web/src/api.ts`、`flowFilters.ts`、`flowPlanes.ts`、`netTopologyGraph.ts`；
> `wist/wist-field-api/src/{api.rs,openapi.rs,upstream.rs}`；
> `wist/wist-evidence`（`flow_window` 查询）。

## 1. 背景与目标

主机流数据（`wist.host_flow/v1`）已经进 `flow_window` 并通过
`GET /api/flows` / `GET /api/flows/peers` 提供列表查询，但目前只有表格/列表，缺少一览视图。
同时 atlas 已有网络拓扑（网域 / 网段 / 主机 / 服务 / 公网 IP 与关联边）。

**目标**：在 field-web（「数据场」）增加一个**流量拓扑图**，把「观测到的通信」叠到 atlas 拓扑上：

- 一眼看清某台主机/某个网域在跟哪些对端通信、流量量级、协议/端口、时间变化；
- 用 atlas 拓扑把节点分层（网域 → 网段 → 主机；外部对端归入 Internet），避免一堆 IP 的毛球；
- **过滤掉小包/小流量**，让默认视图可读（但不丢失、可展开、可下钻）；
- 与现有 `/api/flows`、`/api/flows/peers` 查询口径一致，可点击下钻到既有明细列表；
- **先基于 v1 数据上线**，不阻塞等待 agentd 流记录 v2。

**非目标（本期不做）**：

- 不做暴露面/安全结论，不把流量等同于可达性；
- **不声称「谁发起」「谁访问谁」**：v1 没有 `tcp_flags`/`instigated_by`，`direction=in` 混有本机主动外联的回包（见 §4）；
- 不改 agentd 采集、不改 `flow_window` 存储 schema、不改上行帧格式；
- 不做 L7/域名/SNI、不推断进程/容器归属（容器 netns 本就不在宿主 flow 覆盖内）；
- 不做全量数据加载到浏览器；不新增重型图库依赖（优先复用现有 atlas 图形/SVG 布局做法）。

## 2. 数据来源与现有契约（已核实）

### 2.1 `GET /api/flows`（透传证据服务 `/internal/flows`）

- 查询参数：`host_id`、`peer`（源/宿任一侧命中，IP）、`direction`（`in|out`）、`protocol`（`1|6|17|58`）、
  `exclude`（逗号分隔 IP，源/宿命中即排除）、`bytes_gt`（严格大于）、
  `plane`（`internet` 默认，只留一端公网 / `full` 网卡全流量 / `all` 仅列表）、`since` / `until`（RFC3339，窗最长 31 天，缺省 `until-1h`）、
  `limit`（默认 500，最大 5000）、`cursor`。
- 返回 `rows: FlowRow[]` + `next_cursor`。`FlowRow` 字段：
  `host_id / host_name / ifname / direction(in|out，相对网卡) / protocol / srcaddr / srcport / dstaddr / dstport / icmp_type / icmp_code / window_start / window_seconds / packets / bytes / truncated / partial / partial_reason`。
- 语义：方向相对被观测网卡；`internet` 面只留「一端是公网」，东西向不采；`internet` 与 `full` 两平面字节**不得相加**；60s 窗口聚合；有 `truncated` / `partial` 标志。

### 2.2 `GET /api/flows/peers`

- 参数：`addr`（必填）、`plane`（`internet|full`，**不支持 `all`**）、`since`、`until`、`limit`（≤200）。
- 返回 `hosts[]`：`host_id / host_name / flows_in / bytes_in / flows_out / bytes_out`（对端是源算入站、是宿算出站）。

### 2.3 atlas（经 field-api 的 `/api/atlas/*`）

- `network-domains?limit=200&layer=<physical|container|overlay>`：网域列表（含 `segments`、`hostCount`、`cidr`、`cloudAccount`、`origin/来源`）。
- `topology/network-domain/{id}?layer=...`：单网域拓扑图（节点种类：`NetworkDomain` / `NetworkSegment` / `HostInventory` / `ServiceEntity` / `ServiceInstance` / `ElasticIp` / `Process*` / `ContainerRuntime` …；边包括 `host_network_assoc`、`network_domain_assoc`、`eip_host_assoc` 等）。
- `hosts?limit=500`：主机列表（`id / hostName / machineId / ipAddresses?` 等；以现有字段为准）。
- 现有 `NetworkPage.tsx` / `TopologyPage.tsx` 已用 `@dayu-sec/wist-atlas-graph` 与 `netTopologyGraph.ts` 的布局/合并逻辑（例如 `Default-VPC`、空壳域不进全视角）。

### 2.4 缺口

现有 API 只有**明细行**与**按对端反查**，没有按图的聚合视图。若前端直接拉明细聚合，数据量不可控（单页 5000 行、可能多页）。见 §6 的 P0 决策。

## 3. 功能需求

### 3.1 视图一：单主机流量图（P1 / 核心）

- 选定一台主机（`host_id`）和过滤条件后，画「主机节点 ↔ 各对端 IP（及端口）节点」。
- 节点：主机用 `host_name ?? host_id`，附 `host_id`/IP（取 atlas 或 flow 对侧信息）；对端按 IP 分组，可选按端口拆边。
- 边：同一 `(host, peer, protocol, remote_port? / local_port?)` 聚合；边上同时展示 `out` 与 `in` 两方向的 bytes / packets / 窗口条数（**用无向线 + 两侧分向标注，不用箭头表示发起方**）。
- 点击边 → 展开该边对应的窗口明细列表（限定 `host_id` + `peer` + 协议/端口/时间窗；复用 `GET /api/flows`）。
- 点击对端节点 → 调用 `/api/flows/peers` 看「还有哪些主机连过这个地址」。
- 支持对端节点折叠：按 `/24`/端口聚合（可选，避免节点过多）；Top-N 限制与「其他」聚合（见 §5）。

### 3.2 视图二：拓扑叠加视图（P2）

- 以 atlas 拓扑为骨架：`网域 → 网段容器 → 主机节点`，外部对端归入「Internet」分组（可再按公网前缀/端口折叠）；复用 `NetworkPage` 的域过滤（`Default-VPC`、空壳域）与布局思路。
- 主机来自 atlas `HostInventory`；通过 `host_network_assoc` 放入网段容器；未能 join 到拓扑的主机放「未归属」桶（**不得丢弃**）。
- 流量边叠加在拓扑节点之间：跨网段/跨网域的主机↔主机边（需要 `plane=full`）单独高亮；主机↔公网对端的边汇聚成主机向外/从外的双向流量。
- 对端 IP 若能在 atlas 里匹配到主机/服务（内部地址，`full` 面），节点用 atlas 实体标签；匹配不到标「未匹配」。
- 云侧 EIP/CLB/NAT 关系：atlas 有 `ElasticIp` 等节点/边时，尽量把「经过 EIP 的连线」画到 EIP 节点上并在图上说明；无法匹配的按原始 IP 画。
- 当数据来自 `internet` 面时不得画内部东西向边；视图需要显示当前平面（`internet`/`full`），切换时重新取数，两平面数据不得合并计算。

### 3.3 视图三：时间线 / Top-N（P1/P2）

- 主机维度的 `bytes_in/bytes_out`、`packets`、对端数随时间的柱状/折线（时间桶按所选窗口自适应，最小窗口 60s）；
- Top-N 对端/端口排行（按字节或包数），点击跳入单主机图或明细列表；
- 可发现「新出现的外部对端 / 某时段突增 / 端口扇出」等线索（仅陈列事实，不自动定性为攻击）。

### 3.4 过滤与可读性（核心需求）

- 时间窗预设：15m / 1h / 6h / 24h / 7d（遵循 API 上限 31 天）；显示实际 `since→until`。
- 过滤：`host_id`、`peer`、`protocol`、`port`（对端/本机端口）、`direction`、`exclude`（IP 列表）、`plane`（`internet`/`full`，默认 `internet`）、**最小流量阈值**。
- **小包/小流量过滤（不丢数据）**：
  - 在**查询/展示层**过滤，不在入库层丢弃；
  - 默认隐藏低于阈值的边（阈值可由用户调；可同时有字节和包数下限，**MVP 先提供字节阈值即可**，预设如 1KB / 10KB / 100KB + 自定义）；
  - 被隐藏的边数/聚合量在界面上可见（「已隐藏 N 条小流量」），一键展开或显示为「其他」聚合边；
  - **回包/小流量不是垃圾**：DNS/NTP/keepalive/扫描/C2 心跳都可能是小流量，必须可展开；异常小流量的专项视图（端口/对端扇出等）可放 P2，不并入普通阈值过滤。
- 过滤条件同步到 URL（hash query），可分享/刷新恢复；沿用现有 `FlowsPage` 的 `flowFilters.ts` 校验规则（IP 形状校验、不改写原始地址文本）。
- 空态/错误态：区分「查询成功但无流量」与「读取失败/接口不可用」；明确说明 `internet` 面只采一端公网，持续零记录可能是正常；显示 `truncated`/`partial` 覆盖标记。

### 3.5 语义与文案约束（必须）

- 图上/图例必须写明：**边上的 `in/out` 是相对被观测网卡的方向，不是发起方**；v1 无法区分「主动外联的回包」与「入站发起」。不得写「客户端」「访问来源」「谁连了谁」「暴露」「攻击」。
- 覆盖说明：`coverage=host_partial`、只覆盖被观测网卡（默认路由出口或 `full` 面指定网卡）、只覆盖已接入并授权流采集的主机、60s 窗口聚合、LRU/批量截断可能丢流、容器 netns 不覆盖、默认保留期（`flow_window` 天分区，按部署配置）。
- Join 置信度：atlas 匹配的节点标出依据（IP 匹配/主机名），未匹配/时间差（atlas 快照 vs flow 窗口）要显式标注。
- 两平面数据不混算；不把 `internet` + `full` 的字节相加。

## 4. v2 兼容预留（不在本期实现采集）

`host-ebpf-flow-collection.md` 已把 `instigated_by` / `tcp_flags` 留给 `wist.host_flow/v2`；详细判定规则见
[`../../../../wist/wist-agentd/docs/design/host-flow-initiator.md`](../../../../wist/wist-agentd/docs/design/host-flow-initiator.md)：

- **v1 为何做不到**：`direction` 是相对网卡方向；本机主动外连的回包也是 `in`，所以 v1 的 `in` 同时混有「入站连接发起」与「外连回包」。
- **v2 判据**：采集侧看 TCP 握手包方向（egress SYN→`local`，ingress SYN→`remote`；SYN+ACK 方向可反推），并把连接级结论落到每条记录的 `instigated_by = local | remote | unknown`（恒出现）；没有握手证据/中途中止/NAT 对不上/旧数据 → `unknown`，不得折叠。
- **图的模型**：节点/边仍用无向 + 分向流量；额外携带 `initiator?: "local" | "remote" | "unknown"`（v1 缺失即 `unknown`）。
- **v2 到位后的 UI 过滤**：「仅看对端发起」(`local`/`remote` 按语义选)、「仅看本机发起」、「隐藏回包」＝只留发起方向 `(local && direction=out) || (remote && direction=in)`；`unknown` 单列不折叠。
- `instigated_by=remote` 只说明「对端先发起了这条 TCP 连接」，仍不得写成「本机暴露/访问来源」；暴露仍需监听快照/灯塔实测/云侧入口 join。
- 不改图的数据模型与查询骨架。

## 5. 性能与容量约束

- **服务端聚合优先**：不要依赖前端拉全量 `rows`。建议在证据服务/field-api 增加只读聚合查询（或复用现有 SQL 能力由 field-api 透传参数）：
  - 按 `(host_id, peer_addr, protocol, [port])` 分组，聚合 `bytes_in / bytes_out / packets_in / packets_out / windows`，返回 Top-N + 总条数；
  - 复用 `/api/flows` 的 tenant 闸、参数校验与覆盖标记；不支持把两个 plane 混算。
  - 若 P0 先不做后端聚合：前端必须限制分页上限（如最多 5 页 × 500 行 / 或拉取量上限），并在 UI 明确「仅展示了被截断的范围」，不得静默丢数据画成完整图。
- 前端图规模：节点/边上限（如 200 节点 / 500 边），超出用「其他」聚合或提示；对端按前缀/端口折叠；布局计算放纯函数并单测（参考 `netTopologyGraph.ts` 的做法）。
- 查询时间窗遵循 API 限制（`since/until` 最长 31 天）；大批量操作分页/异步加载，不阻塞主界面。

## 6. 待实现 session 拍板的关键点

1. **聚合放在哪**：在 `wist-evidence` 加聚合查询 + `wist-field-api` 透传新端点（推荐，避免前端全量拉取）；还是先做前端聚合 + 拉取上限。若加端点，名字/参数保持与 `/api/flows` 同口径、同 tenant 闸，并在 `openapi.rs` 登记。
2. **图的渲染方式**：复用 `@dayu-sec/wist-atlas-graph` 及 `netTopologyGraph.ts` 的布局/合并逻辑，还是新增轻量 SVG 图组件（不引入新重依赖）；两种都要有纯函数单测。
3. **默认阈值**：小流量的默认字节阈值与预设档位；是否按主机相对阈值（MVP 建议固定预设 + 可调，别一开始做自适应）。
4. **服务标签 join 范围**：MVP 只做 host/IP 节点，还是同时用监听快照/atlas 服务节点标注端口归属（需确认数据来源与时效标注）。
5. **视图边界**：单主机图与拓扑叠加是否能共用一套组件；是否替换/扩展现有 `FlowsPage`（加 tab）或新建页面与路由（需保持现有「主机流量」「实时流量」页面不破坏）。
6. **时间线时间桶**：按窗口/小时聚合的规则与上下限。

## 7. 验收标准（实现完成时逐条验证）

- **数据正确**：选定时窗/过滤条件，图上各边聚合值（in/out bytes、packets、窗口数）与 `/api/flows` 明细按同一条件求和一致；切换 `plane` 不会把 `internet` 与 `full` 相加；超过 API 上限时有明确提示/截断说明。
- **小流量过滤**：默认隐藏低于阈值；显示隐藏数量；一键展开后可见；阈值调整生效；不可在入库层删数据（验证底层记录仍可查）。
- **拓扑结合**：atlas 网域/网段/主机容器层级正确；多网卡主机不重复计数（沿用 `netTopologyGraph.ts` 的 `hostCount` 口径）；`Default-VPC`/空壳域处理与现有视图一致；未 join 的对端/主机不被丢弃且有「未匹配」标记；时间差/来源标注可见。
- **语义约束**：界面上不出现「发起方/访问来源/暴露」等越界文案；图例明确 direction 语义与 v1 限制；显示覆盖/truncated/partial/plane 标记。
- **交互**：点击边下钻到明细列表且过滤条件正确；对端反查调用 `/api/flows/peers`（按平面限制，不用 `all`）；过滤状态可从 URL 恢复；空结果与接口错误有区分。
- **覆盖的测试**：聚合/过滤/join/布局纯函数用字段区现有约定 `node --test src/*.test.mjs` 覆盖；新增 API 端点（若有）按 field-api/evidence 现有测试与 `openapi.rs` 校验；前端 `npm run build`、`npm test` 通过。
- **v1 兼容**：无需 agentd 变更即可工作；老/新记录混合时缺省 `initiator=unknown` 不影响渲染；模型预留 v2 字段。

## 8. 明确不做

- 不做暴露面判定、不做「谁访问了谁」的因果断言；
- 不展示/不生成全端口、全主机明细的毛球；
- 不在本期改 agentd 流采集、不改存储 schema、不改上行协议；
- 不做进程/容器级归属推断、不做 L7/域名解析；
- 不把回包误当入站证据，不把无流量当无暴露。
