# 暴露面实测：灯塔任务与许可方案（简单模型）

> 状态：方案定稿（2026-12-25）；2026-12-26 按「端口是发现的」（路线 A）修订。
> 依据：[`exposure-reachability-lighthouse.md`](./exposure-reachability-lighthouse.md) §10 / §11 修订；§8.1 的「中心直连灯塔登记 / gateway 本地代登记」是 interim 口径，本方案取代它。
> 范围：共享互联网灯塔 + gateway-stack 办公灯塔；多 vantage；暴露面调查的外部可达性实测。

## 1. 一句话

中心是唯一任务权威与「测试许可」签发方；所有灯塔都从中心拉取发给自己的许可；agentd 不向灯塔取任务，只执行中心下发的暴露面调查任务：先在本机扫描发现监听端口，再按任务里的灯塔地址去关联、被观测；灯塔核对许可与身份后，用观测到的源 IP 和 **agentd 本次调查发现并提交的端口**（受许可上限约束）完成探测，结果写进同一份 `exposure.reachability`。

## 2. 部署形态

| 组件 | 形态 | 说明 |
|---|---|---|
| 共享互联网灯塔 | `wist-light-stack` | 由 `wist-gateway-stack` 去掉数据面等复制而来；保留身份 / 注册 / 拉取 + light + web；注册时上报 lighthouse 地址（internet vantage）；多租户共用 |
| 办公灯塔 | `wist-gateway-stack` 内集成的 `wist-light`（控制台并入 `wist-gateway-web` 的「灯塔探测」页） | 随 gateway-stack 注册时上报办公灯塔地址（internal vantage，如 `internal-<gateway_id>`）；只服务本客户 / 本栈 |
| 中心 | 「客户灯塔任务队列」+ 灯塔节点登记 + 许可拉取接口 | 复用 gateway 的纳管 / 认证 / 拉取；不主动连接灯塔；许可不预置端口（留空 = 由本次调查发现） |
| agentd | 执行暴露面调查任务，本地 discover 监听端口 | 扫描完整监听集合得到发现端口；按命令里的灯塔地址关联时提交发现端口；结果并入同一份 `exposure.reachability` |

## 3. 核心概念

- **测试许可**：中心签发的一条授权记录，绑定 `tenant / env / agent X / vantage / kind / mode / ttl / 取件号 / 端口上限（max_targets）`；`max_targets` 来自中心 `[light].max_targets`（拉取响应下发，灯塔本地 `probe.max_targets_per_task` 为安全上限，取小）。许可不携带预置端口（固定端口模式已删除：带预置 `targets` 的许可入账即被拒绝）；端口一律来自本次暴露面调查发现的监听端口。许可存放于中心任务队列；每台灯塔只能拿到发给自己的许可。
- **取件号**：一次调查一个（同一次调查共用）；只是关联号，不承载范围；随暴露面调查命令下发给 X。
- **vantage**：灯塔实例的观测点标识（`internet` / `internal-<gateway_id>`），结果按 vantage 分别记录。
- **发现端口集合**：agentd 在本次暴露面调查中，从**完整本机监听集合**提取的 TCP IPv4、非 loopback、去重保序端口；不受报告 `rows` 展示截断（`top`）影响。端口是发现的事实，不是中心或用户选定的参数。
- **关联**：agentd 按调查任务给的灯塔地址，用既有 agent 身份 + 取件号 + 发现端口去灯塔；灯塔把预置许可与这次连接对上，并在许可上限内探测提交的发现端口。

## 4. 流程

### 4.1 调查发起

1. 中心生成一次调查的取件号，并把「测 agent X、ttl、取件号、端口上限」分别写入被选中灯塔的许可队列：客户所有灯塔（办公灯塔）+ 共享互联网灯塔。许可里**不预置端口**（`ports` 为空 = 由本次调查发现）；接口不接受 `probe` / `ports` 固定端口参数。
2. 中心把暴露面调查任务派给 X（经既有控制通道）；命令里带：客户所有灯塔地址 + 共享互联网灯塔地址（含 vantage 标识）+ 取件号。
3. 各灯塔出站从中心拉取发给自己的许可（复用 gateway 的节点认证与拉取方式）。

### 4.2 agentd 执行

1. agentd 执行暴露面调查任务：本机监听快照等既有部分照旧；同时从完整扫描集合计算**发现端口集合**（TCP IPv4、非 loopback、去重保序），不受 `rows` 展示截断（`top`）影响。
2. 若发现端口为空：不向任何灯塔认领；监听扫描可用时报告写「外部可达性实测未执行：未发现非回环 TCP IPv4 监听端口」，扫描不可用/不完整时写「监听扫描不可用或不完整，无法确定可测端口」；状态均为 `unknown`，不得写成未暴露。
3. 对任务里的每台灯塔：出示既有 agent 身份 + 取件号 + `ports: [发现端口]`，去灯塔关联。
4. 灯塔核对三条：有发给自己的、针对 X 的有效许可；来者认证身份就是 X；取件号对。全满足才继续。
5. 灯塔确定探测目标：拒绝带预置 `targets` 的许可（不再兼容固定端口模式），只使用 agent 提交的发现端口：最多取前 256 个输入端口，去重并跳过 0，再按许可 `max_targets` 与本地 `max_targets_per_task` 取小截断；一个端口都没有则拒绝认领。灯塔从这条连接观测源 IP，只对这个源 IP、只对上述目标做 TCP 握手并立即断开。
6. 结果返回给 agentd；agentd 作为 `exposure.reachability` 按 vantage 写入同一份调查报告（IVSREP → 证据库）。
7. 某台灯塔失败 / 不可达 / 未配置：该 vantage 记 `unknown`，不影响其它 vantage 和本机快照；绝不记成「未暴露」。

## 5. 安全边界（为什么不会变成攻击）

- **无许可不测**：没有中心队列里发给自己的许可，灯塔不探测任何目标。
- **许可绑定 agent X**：只有认证为 X 的连接才被接受；别的 agent 拿取件号也关联不了。
- **目标 IP 只取这次认证连接的源 IP**，不接受请求指定的任意地址。
- **端口来自发现事实，受许可上限约束**：agentd 只能提交本机暴露面调查发现的 TCP IPv4 非 loopback 端口（去重），灯塔校验合法性并按许可 `max_targets` 截断；不能指定第三方 IP、协议、模式，也不能扩大许可主体 / 有效期 / 取件号。认领请求体限 8KB、端口输入先截断到 256；灯塔地址默认只收 `https://`（明文 `http://` 需显式 `[light].allow_insecure_http = true` 开发开关）；监听扫描不完整时记为 `unknown` 且不认领灯塔。
- **有效期由 TTL 限定，可撤销；限流 / 并发 / 配额按租户与 agent 分级**。
- **agentd 不能改许可**（主体 / 上限 / 有效期 / 端口上限），也不能向灯塔取任务；探测端口只来自它提交的发现端口，并受输入上限（256）与许可 `max_targets` 双重截断。
- 共享互联网灯塔的许可按租户隔离；办公灯塔只拿本客户 / 本栈许可。
- **共享互联网灯塔注册授权**：`kind=internet` 会拉取全租户许可，只有中心 `[light].internet_gateways`（栈侧 `LIGHT_INTERNET_GATEWAYS`）里列出的 gateway 节点才能注册 / 拉取；未列出的网关注册被拒（403）。
- **灯塔 kind 不可变**：`internal → internet` 原地改 kind 被拒；网关-客户绑定变更后，办公灯塔必须先重新注册，拉取时也复核当前绑定与租户过滤（不会带走旧租户队列）。

## 6. 接口 / 数据要点（逻辑）

- **中心灯塔任务队列**：按灯塔分别入队；任务字段：`tenant_id, env_id, agent_id, vantage_id, kind(internet|internal), mode, ports(可为空 = 发现模式), ttl, probe_token, status, result?`。共享互联网灯塔的队列里会有多租户任务（每条带 tenant）。
- **中心管理接口**：`POST /api/v1/admin/gateways/{gw}/agents/{agent}/investigations` 不再接受 `probe` / `probe.ports` 字段（出现即按未知字段 422 拒绝）；开放面接口同样不暴露固定端口参数。授权列表展示授权范围；发现端口与实测结果见调查报告 / 灯塔探测记录。
- **灯塔节点登记**：`lighthouse_id, kind, tenant_id(internal 必填 / internet 空), endpoint, cert/CA 信息`，由 `wist-light-stack` / `wist-gateway-stack` 注册时上报。
- **中心给 agentd 的调查命令**：原有字段 + `lighthouses: [{lighthouse_id, vantage_id, kind, endpoint, probe_id, network?, ca_pem?}]` + 取件号
  （`network` 为灯塔侧网段 CIDR，可选；来自 lighthouse 节点注册）。
- **灯塔关联接口**：agentd → lighthouse，出示 agent 身份 + 取件号 + `{ports: [本次发现端口]}`；返回逐端口结果（带 vantage / 时间 / side_effect）。

## 7. 待确认（minor）

- 取件号：建议一次调查一张、所有目标灯塔共用（本方案按此）；若按灯塔分开亦可，命令里需每灯塔一条。
- 共享互联网灯塔的 agent 信任根：统一租户 agent CA（方案 A）还是分租户多 CA。
- 结果回传：沿用 agentd 调查报告（当前方案）；不做中心向灯塔对账。

## 8. 实施步骤（P0）

1. ✅ **中心**：灯塔节点登记 + 客户灯塔任务队列 + 许可拉取接口（复用 gateway 认证 / 拉取）+ 调查命令带灯塔地址列表和取件号。
2. ✅ **`wist-light-ctrl`**：从中心拉许可（替代中心直连登记）；调整 agentd 关联接口；增加 `vantage.kind` + `vantage_id`；结果带 vantage。
3. ✅ **`wist-light-stack`**：从 `wist-gateway-stack` 去掉数据面等复制；保留身份 / 注册 / 拉取 + light-ctrl + light-web；注册时上报 lighthouse 地址。
4. ✅ **`wist-gateway-stack`**：集成 `wist-light`（`scripts/init-light.sh` + `identity/light` 投影；控制台并入 `wist-gateway-web`「灯塔探测」页，不再部署独立 `wist-light-web`）；注册时上报 internal 灯塔地址；agent 信任根与网关一致（网关 CA / agent CA）。
5. ✅ **gateway / gwlinkd**：透传调查命令里的 `lighthouses` + 取件号（只做通道，不解释范围）；gwlinkd 把 `credential.json` / 中心信任锚写成身份目录属组可读（0640）供办公灯塔投影。
6. ✅ **agentd**：解析 `lighthouses` + 取件号；在暴露面调查任务中本地扫描发现端口（完整监听集合、不受 `rows` 截断影响），逐灯塔认领时提交发现端口；发现 0 个端口时不认领并写明确 `unknown` 证据；合并结果写入 `exposure.reachability`（每灯塔一节，按 vantage）。
7. ✅ **端口发现式修订（2026-12-26，路线 A）**：中心删除 `probe` / 固定端口参数（许可不预置端口）；light-ctrl 接受认领请求的可选 `ports`，**不再兼容**许可预置 `targets`（非空即拒），发现端口先去重/跳过 0（输入上限 256）再按许可上限截断并探测，无端口则拒绝认领；记录视图回填实测 targets。
8. ⏳ **测试与版本门**：多 vantage、单灯失败、未配置、TTL / 撤销、跨租户、旧版本拒收（`deny_unknown_fields`）；发布顺序：先 light-ctrl，再中心 / agentd（旧 agentd 遇空 `targets` 会认领失败；新 agentd 遇旧 light-ctrl 会因 `ports` 字段被 400）。
   - 已完成 dev 端到端正向联调：中心签发两灯许可 → 两灯拉取 → agentd 本地发现 16 个端口并提交 → 两灯 claim → 报告含两条 `exposure.reachability`（`internal-X4` / `internet`，端口为发现集合）；错误 token 认领被 403 拒绝。
   - 已完成 dev 负向端到端：管理面无/错令牌 401、带 `probe` 422、错 token / 跨 agent / 跨租户 / 跨灯塔 403/404、空端口 400 且任务可继续认领、超大请求体 413、端口 >256 截断、过期 / 撤销 409、旧预置 `targets` 许可 ingest 拒收、单灯不可达该 vantage `unknown` 而他灯正常。
   - 剩余：各仓版本号与发布顺序；Windows 实机验证（见 `wist-agentd` issue）；「未配置灯塔 / 0 端口 / 扫描不完整」栈级演练待补（后者有单测）。
9. ✅ **路径绑定验证（binding，P0）**：agentd 从 `[light].binding_port_candidates`（默认 `[443, 80, 8443, 8080]`，空 = 关闭）挑空闲且不在发现端口的端口临时监听（一次调查共用一个端口 + 一次性 nonce，短 TTL / 连接数上限，claim 结束关闭）；claim 带 `binding{port, nonce}`；灯塔从认证会话观测到的源 IP 连该端口做 HMAC 挑战应答，结果写 `ProbeResult.binding{port, outcome}`；报告 `exposure.reachability` 标 `egress_attribution`（`direct_interface` / `verified_path` / `reachable_but_unauthenticated` / `egress_only`）。dev 两灯塔实测 `verified`（18443）。发布顺序：先 light-ctrl 再 agentd。
10. ✅ **主机 / 网络暴露分层与网关暴露等级（2026-12-26）**：主设计 §13。网关管理面设置网络暴露等级（`GET/PUT/DELETE /api/v1/admin/exposure/settings`，`wist-gateway-web`「节点配置」页「暴露面等级」卡片；0 internet / 1 office / 2 restricted / 3 isolated，越界 400；未设置 = unknown；不落部署配置）在发起 `exposure` 调查时注入 `network_exposure_level`（调用方不可自报）；agentd 在每条 `exposure.reachability` 上写 `network_exposure_level` 与声明映射的 `threat_level`（high / medium / low / none / unknown），`exposure.listeners` 不变；资产风险汇总 / join 由另外系统实现。dev 实测：设 `network_level = 1` → 两条 `exposure.reachability` 均 `threat_level = medium`；清除设置 → `threat_level = unknown`。
11. ✅ **灯塔侧网段与方向结论进扩展事实（2026-12-27）**：主设计 §16。`[vantage].network` 可选字段
    （仅 internal 办公灯塔：宿主 localize 从默认路由网卡取 IPv4 CIDR，`LIGHT_NETWORK_CIDR` 覆盖，不从容器网卡猜；
    internet 灯塔不自动探测也不上报/展示）→ 中心节点表
    `lighthouse_nodes.network`（启动幂等加列）→ 命令 `lighthouses[].network` → agentd 报告标签
    `internal-DAYU01（灯塔侧 10.168.0.0/24 → 本机 10.158.0.10）`；`wist.extfact.exposure/v2` 新增逐行
    `vantage_network` / `direction` 与顶层 `reachability_directions[]`（含认领失败 `failure_class`），Atlas
    迁移 `0034` 入库并在主机拓扑/OpenAPI/前端展示。发布顺序：center/gateway → light-ctrl+stacks → Atlas → agentd。

## 9. 验收

- 一台有公网入口的主机：internet + internal 两 vantage 各自出现结果；`reachable` 只算暴露证据。
- 发现端口是完整扫描集合：即使 `rows` 因 `top` 展示截断，发现集合中的端口仍被提交并按上限探测；超过 `max_targets` 的超额端口不探测且记录截断/覆盖信号。
- 发现 0 个非回环 TCP IPv4 监听端口或监听扫描不可用/不完整：不认领灯塔，报告写「未执行外部实测」/ `unknown`（区分「未发现」与「无法判定」），不得写「未暴露」。
- 请求体带 `probe` / `probe.ports`：被接口拒绝（422），不存在固定端口语义。
- 一台无公网入口的主机：两 vantage 均 `refused / timeout / unknown`，不得写「未暴露」。
- X 拿错取件号 / 别的 agent 拿取件号：灯塔拒绝。
- 某台灯塔不可达 / 未配置：该 vantage 标 `unknown`，其它部分正常完成。
- 吊销 agent / 撤销任务：过期后不可再关联，不产生新结果。
- 共享互联网灯塔多租户：A 客户的许可不会出现在 B 客户 / 别家 agent 的关联中。
- 出口 IP 归属：每条 `exposure.reachability` 带 `egress_attribution`；`egress_only` 不得直接说成「主机 X 的端口暴露」；`verified_path` 只证明验证端口，不自动推出发现端口的映射。
- 网关暴露等级：管理面设置 `network_level` 为 `0..=3` 时，`exposure.reachability` 上的 `network_exposure_level` / `threat_level` / `detail` 人话符合声明映射（`0→high`、`1→medium`、`2→low`、`3→none`）；未设置时 `threat_level = unknown`；`exposure.listeners` 不带该字段；调用方请求体不能自报等级（未知字段 422）；越界 `PUT` 回 400。
