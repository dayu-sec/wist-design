# 暴露面实测：灯塔服务（wist-lighthouse）

> 状态：**设计稿**（2026-12-16）。记录「外部可访问性实测」的逻辑与已定决策；不写报文级细节。
>
> 前置：[`investigation-security-surfaces.md`](./investigation-security-surfaces.md)（安全向调查面、`exposure` 只读定位与 `unknown ≠ ok`）、
> [`investigation-surfaces.md`](./investigation-surfaces.md)（调查授权轴、只出证据）、
> [`../../../../wist/wist-gateway/docs/design/agent-identity-mtls.md`](../../../../wist/wist-gateway/docs/design/agent-identity-mtls.md)（agent 身份：客户端证书 mTLS、唯一 `agent_id`、URI SAN、应用层吊销）、
> [`../../../../wist/wist-agentd/docs/design/agentd-investigation.md`](../../../../wist/wist-agentd/docs/design/agentd-investigation.md)（执行侧 `investigate exposure`）。

## 0. 结论

1. **主机看得见绑定地址，看不见可访问性。** NAT / 安全组 / 防火墙 / 端口映射 / LB 都在主机视角之外；本机 `investigate exposure` 继续只出「谁在听、绑在哪」的证据，不判「是否暴露」。
2. **暴露面 = 本机监听面 × 外部实测可访问性。** 由公网侧的灯塔服务从外部真实发起连接，与主机监听快照相交。
3. **结论的最小单位是 `(地址族, 协议, 端口)`，不是一个主机级布尔值。** 每条证据带 `vantage` 与时间；`unknown` 不能显示成「未暴露」。
4. **任务是 `wist-center` 在灯塔上预登记的授权记录。** token 只是取件号/关联号；授权主体（tenant / env / agent / vantage / kind）、模式、有效期与目标端口**上限**存在灯塔的许可记录里，不随 token 走。
   **目标端口是本次暴露面调查在本机发现的事实**：由 agentd 本地扫描后随认领提交给灯塔，中心不在签发前挑选 / 要求填写端口（路线 A，见 §11）。
5. **agentd 重新回到执行端。** 它只负责去领任务、在连接上触发探测、上报本地事实和执行状态；可访问性结果由灯塔直接给 center，不依赖 agent 自述（也就无需结果签名来防 agent 伪造）。
6. **仍然只出证据，不判安全结论。** 是否「暴露/有风险」由 center 把监听面、灯塔结果、云侧 EIP/NAT/安全组/LB、入站流 join 后判定。
7. **系统只做证实，不输出主机/网络级「未暴露」结论。** 否定所需的完备性（主机/容器/短命端口、所有公网入口、来源策略、时间性、探测链路健康）现实中无法获得；因此结论只包含正向可访问证据 + 覆盖范围/未知项，文案用「未发现暴露证据」并带覆盖范围，永不输出 `not_exposed` / 「安全」。

## 1. 为什么不用 traceroute / 端口扫描

| 手法 | 能说明什么 | 为什么不够 |
| --- | --- | --- |
| 本机读监听表（既有 `exposure`） | 哪些端口在听、绑定地址、属主进程 | 不涉及外部可访问性 |
| TTL 逐跳 / traceroute | 是否在 NAT/CGNAT 后、大概的上游形态 | 出向路径 ≠ 入向可访问；NAT 映射、安全组、防火墙全不可见；ICMP 常被丢弃、多路径不稳定 |
| 本机主动连扫端口 | 本机哪些端口 accept | 拿不到绑定范围/进程；有副作用；UDP 无 LISTEN；容器 netns 覆盖不到；本质上还只是本机视角 |
| 灯塔回连（本设计） | 在时刻 T、从公网某 vantage、对某 `IP:端口` 真的完成了握手 | 只是「这一个 vantage、这一时刻、这一个端口」的测量证据；需多 vantage、按端口/地址族分别记录，并保留 `unknown` |

## 2. 角色与信任关系

```
wist-center ◀──(节点认证，出站拉取)── wist-lighthouse   ① 从中心任务队列拉取发给自己的许可
     │
     └──(既有认证控制通道)──> agentd                    ② 调查命令带灯塔地址 + 取件号，只投给目标 agent
                                  │
                                  └──(出站连接 A，既有 agent 身份)──> wist-lighthouse
                                                                      ③ 按调查任务去关联 → 回连探测 → 记录结果
```

| 角色 | 职责 | 不该做 |
| --- | --- | --- |
| `wist-center` | 发起任务；把测试许可写入客户灯塔任务队列（主体 + 有效期 + 端口上限，端口留空表示由本次调查发现）；把客户灯塔地址与取件号随调查命令下发给目标 agent；从调查报告 join | 不主动连接灯塔；不在签发前挑选 / 要求填写端口；不把可访问性结论建立在 agent 的 work result 自述上 |
| `wist-lighthouse` | 认证自己的节点身份、从中心任务队列拉取许可；认证 agent；按许可（主体 / 有效期 / 模式 / 端口上限）与 agent 提交的**本次发现端口**发起回连探测；记录观测源 IP 与逐目标结果 | 不做判定、不做全端口扫描、不转发业务数据、不信任 agent 自报的 tenant / env / agent / 目标 IP / 协议 / 模式 |
| `agentd` | 执行暴露面调查任务：本地扫描完整监听集合，得到发现的 TCP IPv4 非 loopback 端口；按任务里的灯塔地址关联时把**发现端口**提交给灯塔；上报执行状态与本地事实 | 不向灯塔获取任务；不能改许可（主体 / 上限 / 有效期 / 取件号）、不能指定目标 IP、不能伪造结果、不新增第二套长期凭据 |
| `gateway`（既有） | 既有控制通道的一部分；gateway-stack 集成办公灯塔并随栈注册上报地址 | 不成为第二套任务权威 |

## 3. 已定决策（逻辑）

- **D1（发起方与许可来源）**：`wist-center` 是唯一任务权威与测试许可签发方。所有灯塔（共享互联网灯塔与 gateway-stack 办公灯塔）都**出站拉取**中心任务队列里发给自己的许可；中心不主动连接灯塔，灯塔也不需要能被 center 访问。网络方向与现有「agent / gateway 出站」一致。
- **D2（任务权威）**：灯塔相信的是中心任务队列里发给它的测试许可（绑定 tenant / env / agent / vantage / kind / 模式 / 有效期 / 取件号 / **最大目标端口数**）；端口由认证 agent 在本次调查中从本机发现并随认领提交，灯塔只在许可的上限与上述绑定范围内接受（见 D6 / D12 / §11）。灯塔拉取许可时认证自己的节点身份（复用 gateway 的纳管 / 认证 / 拉取机制）。任何主体都不能直接向灯塔塞任务。
- **D3（token 的定位）**：token 是 opaque 的取件号/关联号，一次性、短命、不可猜；**不承载范围**。范围（目标 agent、模式、有效期、租户、端口上限）只在灯塔许可记录里；发现端口不随 token 走，由已认证 agent 在认领时提交。
- **D4（下发）**：token 只经既有认证控制通道发给唯一的目标 agent（agentd 有唯一 `agent_id`，控制面按它派发，不会乱送）。不新增 agent 的长期凭据。
- **D5（认领人身份绑定，不可省）**：灯塔必须核对「登记的 agent == 当前连接认证出的 agent」。理由不是怕 token 泄露，而是**目标 IP 来自本次连接观测到的源 IP**：若不核对认领人，任何拿到 token 的人连上来都会被测、结果却挂到目标 agent 名下，证据被污染。agentd 用既有身份体系证明自己。
- **D6（探测范围与目标）**：灯塔不读 token 里的范围，也不接受请求里的 tenant / env / agent / 目标 IP / 协议 / 模式；目标地址只取认证会话观测到的源地址（防止灯塔变成扫描器/SSRF 跳板）。端口由认证 agent 从本次本机暴露面调查的**完整监听集合**里发现后随认领提交（TCP IPv4、非 loopback、去重）；灯塔拒绝带预置 `targets` 的许可（不再兼容固定端口模式），只对源 IP 的这些发现端口做 TCP 握手即断，且按输入上限（256）与许可上限（`max_targets`）截断。
- **D7（结果来源）**：可访问性结果由灯塔记录并返回给认领它的 agentd；agentd 作为调查报告的 `exposure.reachability` 节上报（D15 / D17），中心不主动向灯塔拉取结果（对账可选）。
- **D8（幂等与生命周期）**：任务一次性、短有效期、可撤销；同一任务重复认领幂等返回同一结果，不重复探测；过期未认领、未取结果、灯塔不可访问都归为 `unknown`/过期，不是「未暴露」。
- **D9（吊销）**：center 不再为被吊销的 agent 登记新任务；在途任务靠短有效期自然失效；不需要给灯塔同步整份吊销名单（如将来要求即时生效，再评估在线校验，见 §8）。
- **D10（只出证据）**：沿用 `judged=false` 与「证据在边缘/外部、判断在中心」。最终结论由 center join：
  本机监听快照 × 灯塔逐端口实测 × 云侧 EIP/NAT/安全组/LB × 反代/LB 前置 × 入站流历史。
- **D11（部署形态：多租户共享灯塔）**：灯塔是所有租户共用的公网服务；租户隔离靠「登记/取结果时 center 的服务身份限定租户」+「认领时 agent 证书的 URI SAN 租户与登记租户一致」两层共同保证。灯塔需要按租户维护 agent CA 信任锚（验链后核对 SAN 的 tenant/env/agent_id），登记/结果/探测任务按租户隔离，限流、并发与配额按租户/按 agent 分级（防邻居噪音）。共享互联网灯塔从中心拉取各租户里指向 internet vantage 的许可；办公灯塔只拉本客户 / 本栈的许可。
- **D12（v1 允许测试真实监听端口）**：`existing_listener` 从补充升为 v1 必需能力；**端口由 agentd 在本次暴露面调查中从本机完整监听集合发现**（不受报告 `rows` 展示截断 / `top` 影响），认领时提交给灯塔；中心不在签发前选择端口，中心接口也不接受固定端口参数。灯塔只做 TCP 握手即关、不发送应用层数据、不重试、限速、任务短命，且端口数量受许可上限约束；被选真实端口仍需遵守「可访问 ≠ 归属」：只有本地观察 / 监听快照匹配 / 云侧入口关系才能把结果归到本机服务，默认保留 `terminated_at_host=unconfirmed`。发现 0 个可测端口时**不认领灯塔**，报告写明未执行外部实测，不得写成未暴露。`test_listener` 保留为后续补充模式（当前未开放，不走中心固定端口参数）。**2026-12-28 起** Linux 上的 agentd 可在认领探测窗口内做本机入站观测（原始套接字只看 IPv4/TCP 头，需 `CAP_NET_RAW`）：对 `tcp/v4` 且结果为 `reachable`/`refused` 且命中该端口入站 SYN 的目标，把 `terminated_at_host` 升为 `confirmed` 并写 `local_inbound=syn_from_<src>:<port>`；未命中/不可用分别写 `not_observed`/`unavailable` 并保持 `unconfirmed`（不做事后流量库关联）。该确认只证明 TCP SYN 到达本机，不代表应用层协议/业务归属，仍不改变 `judged=false`。
- **D13（v1 协议范围）**：v1 只做 **TCP IPv4**；IPv6 与 UDP 明确记 `unknown`（后续再扩）。结论单位仍是 `(地址族, 协议, 端口)`，证据模型不封死扩展。
- **D14（归属策略）**：接受 `existing_listener` 默认 `terminated_at_host=unconfirmed`，先靠监听快照 + 云侧入口绑定 join 佐证；强确认（nonce）留给 `test_listener` 或后续本地埋点。
- **D15（结果落点：走现有调查/证据链路）**：可访问性结果最终作为调查报告落**证据服务**，复用现有调查链路：center 登记灯塔任务后，以调查命令带 `cmd_id / probe_id / 取件号` 下发；agentd 认领、探测，把灯塔结果与本地事实作为调查报告上报（`IVSREP`）→ 数据面 sink → 证据服务（`cust_id` + `cmd_id`）→ center 按 `cmd_id` 检索。**不新增证据写入中继、不让灯塔直连证据服务、center 也不需要 `evidence:write`**。灯塔只短期保存任务/结果；center 可按 `probe_id` 向灯塔对账（对代理自述结果的交叉验证，v1 可选）。
- **D16（报告承载：`exposure` 现有的可选节 `exposure.reachability`）**：不新增调查 topic；在现有 `exposure` 调查报告里加一个**可选节**。默认 `investigate exposure` 仍是纯本机只读快照（`listeners`）；仅当 center 随命令下发了灯塔任务（`probe_id` / 取件号）时才执行外部回连并上报该节；发现 0 个可测端口时不认领灯塔，写「外部可访问性实测未执行」的 `unknown` 节；无任务时省略该节（均不得填成 `not_exposed`）。该节逐条记录 `(地址族, 协议, 端口)` × `vantage` × 时刻的 `reachable / refused / timeout / unreachable / unknown`、`terminated_at_host`（v1 `existing_listener` 默认 `unconfirmed`），并标 `side_effect = tcp_handshake_only` 与覆盖/时限；报告继续 `judged=false`，不与 `listeners` 节合并成暴露结论。
- **D17（结果可信度：沿用现有调查信任模型）**：v1 不做灯塔签名回执、也不要求 center 按 `probe_id` 向灯塔对账——agentd 上报的调查报告与其它调查同一信任级。灯塔只短期保留任务/结果用于幂等重试与生命周期，不再作为 center 必取的结果源。

## 4. 探测模式与语义边界

| 模式 | 谁定端口 | 逻辑含义 |
| --- | --- | --- |
| `existing_listener`（主体，v1 唯一开放） | **agentd 本次调查从本机完整监听集合发现**（TCP IPv4、非 loopback、去重），认领时提交；灯塔按许可 `max_targets` 校验截断 | 直接回答「这个真实服务能不能从公网连上」；只做 TCP 握手即关闭，不发应用层数据，不重试、限速、一次性授权 |
| `test_listener`（补充，后续） | 未来按单独模式显式授权（云侧映射 / 安全组 / 待上线端口或用户指定）；当前 v1 不开放，中心接口不接受固定端口参数 | 验证「这条路径对这个端口通不通」；端口被占用或无权限绑定就如实报失败，**不自动换端口、不抢真实服务端口**（不得用 `SO_REUSEPORT` 共用） |

固定语义：

- **端口是发现的，不是选定的**：发现集合来自完整扫描结果（TCP IPv4 非 loopback、去重），不能从报告展示行（被 `top` 截断）反推，也不能由接口参数指定；超过许可上限的端口不探测，需记录覆盖/截断信号。
- **发现 0 个端口**：不认领灯塔任务，报告写明「未执行外部实测」，不得写成未暴露。

- 结论按 `(地址族, 协议, 端口)` 记录，每项结果为 `reachable / refused / timeout / unreachable / unknown`；只有 `reachable` 是暴露证据，超时/无法探测记 `unknown`。
- 不自动扫全端口；不把「某个端口被挡」外推为「主机未暴露」；不把 `test_listener` 的结果外推为真实服务的结果。
- UDP 没有握手，默认不测或记 `unknown`；需应用层协议探针时另议。
- 地址族（v4/v6）分开测：一个通不代表另一个通。

## 5. 结果解释的限定条件（写入展示与文案）

- **路径不对称**：`agentd → 灯塔`（观测出口 IP 的那条流）与 `灯塔 → agent`（回连探测）是两条独立连接，可能经过不同的运营商/防火墙/NAT/策略路由/入口 LB。观测到的出口地址只是「到该 vantage 这条出向流的源地址」，不是主机全部方向的外部地址，不能据此推断入向可访问；回连结果也只描述「该 vantage 此刻走的这条路径能否双向握手」，换 vantage/换出口可能不同。多 WAN/NAT 池/云 NAT 网关下不同灯塔看到的出口 IP 本身就可能不同；入向端口映射可能落在另一条链路/EIP/LB 上（需云侧资产 join 才能知道）。TCP 握手失败只说明该路径该端口不可访问，不说明主机对其它路径也未暴露。
- **vantage 相关**：单个灯塔的结果只是「从该 vantage 可访问」。防火墙/安全组可能只放行灯塔源 IP、或限制来源地区。至少两个不同位置的 vantage 才能更接近「对互联网暴露」。
- **时间相关**：是时刻 T 的测量，不是永久属性；结论有有效期，需要时重测。
- **端口/映射相关**：路径上的 NAT 端口映射、云安全组、主机防火墙都是逐端口的；主机不知道外网把哪个外部端口映射到自己内部端口——映射号不同会假阴性；无映射/未放行就应如实报 `refused/timeout/unknown`。
- **hairpin / 同网段**：灯塔与主机共享 NAT 时回连成功是本地环回，不是公网可访问；需要 vantage 自检（观测到的 agent 出口 != 灯塔自身出口）与 agent 侧来源校验。
- **可访问 ≠ 归属**：TCP 握手成功只证明「从该 vantage 到出口地址:端口」有人完成了握手，不证明终止点在本机、也不证明命中本机那个监听服务（可能是 LB/反代/防火墙代答、共享 NAT 后另一台机器、hairpin、或本机根本没有该端口监听）。证据模型必须把 **可访问性** 与 **归属本机** 分开：`reachable_from_vantage` 是灯塔事实；`terminated_at_host` 标为 confirmed / unconfirmed / contradicted，只有 `test_listener` 的 nonce 命中、或探测时间窗内本机观察到该入站连接（且监听快照匹配）才能 confirmed；`existing_listener` 默认只能通过监听快照 + 云侧直绑/入口关系佐证，否则保留 unconfirmed。展示不得把「出口地址可访问」写成「本机服务暴露」。
- **代理与多出口**：agentd 经代理出网时观测到的是代理出口；多 WAN / 策略路由 / NAT 池下不同灯塔可能看到不同出口 IP——按 vantage 记录，不强行合并。
- **覆盖缺口**：容器 netns、短命监听、反代/LB 前置都不是主机单点快照能覆盖的；需要有对应侧的数据或显式标为覆盖不到。
- **证据不对称（成功可证真，失败不能证假）**：一次成功的探测（真外部 vantage + 命中本机服务的归属佐证 + 指定地址族/端口）即是「暴露」的存在性证明；但任何次数的不成功只能说明「该路径/该来源/该时刻不可访问」，可能是无监听、防火墙/SG/NAT 未放行、只放行其他来源或地区、多 WAN/IPv6 另一入口、瞬时丢包等——单 vantage 或有限 vantage 都不能推出「未暴露」。否定结论只能来自配置完备性（无非 loopback 监听 + 安全组/NAT/防火墙无任何外部来源可访问规则），单独列为 `config_denies_ingress` 类证据并标注「基于配置，非穷举探测」；探测失败一律汇入 `unknown / not_proven` 并记录覆盖范围。
- **`unknown ≠ 未暴露`**：任何失败/未测（灯塔不可访问、绑定失败、UDP、容器 netns）都不得渲染成「安全」或「未暴露」。

## 6. 为什么不走「网关签授权、agent 携带」

已比较过两条逻辑路线：

| 路线 | 形态 | 取舍 |
| --- | --- | --- |
| 签名授权由 agent 携带 | 网关签一份范围授权，agent 连同结果带回 | 灯塔离线验签，不依赖 center 在线；但需要给 agent 分发/理解授权，且结果需签名回执才可信 |
| **预登记 + 取件号（采用）** | center 先在灯塔登记授权（主体 + 有效期 + 端口上限），再给 agent 一个取件号来认领 | 主体/上限/有效期只存在灯塔，agent 改不了；发现端口由认证 agent 在认领时提交，灯塔在许可上限内校验探测；结果由灯塔直给 agent 再进报告，无需结果签名；代价是 center 必须能出站连灯塔，且登记有生命周期 |

选择预登记路线的理由：`wist-center` 本来就是发起方；agentd 已有唯一 ID 且任务经既有认证通道下发不会乱送；这样 agentd 完全退回执行端，信任边界最少。

## 7. 明确不做

- 不做安全判定（不输出「已暴露/安全」结论，只出证据）。
- 不做全端口扫描、不做任意目标/任意端口的探测服务（非扫描器、非 SSRF 跳板、非端口转发）。端口只能来自认证 agent 本机暴露面调查的发现结果（且受许可上限约束），目标 IP 只能是认证连接的源 IP。
- 不做数据面代理，不转发业务流量。
- 不给 agent 新增第二套长期凭据；不把 token 当长期授权。
- 不把 `investigate exposure` 的只读证据定位改掉；本能力是它的外部可访问性补充，不是替代。

## 8. 待决 / 后续

已定：部署形态 = 多租户共享灯塔（D11）；v1 允许 `existing_listener` 真实端口探测（D12）；v1 协议 = TCP IPv4（D13）；`existing_listener` 默认归属 `unconfirmed`（D14）；结果进证据服务（D15）；挂在现有 `exposure` 报告可选节（D16）；沿用现有调查信任模型、不做对账/回执（D17）。

1. ~~目标端口选择与两阶段流程~~ **已定（2026-12-26，§11）**：端口由 agentd 本次暴露面调查在本机发现后随灯塔认领提交，不需要两阶段，也不由中心选择 / 填写。
2. **灯塔任务/结果短期保留多久**：仅用于幂等重试与生命周期；与证据保留期的边界。
3. **登记记录的保存与过期**：灯塔重启/丢失登记记录时的语义（应为任务无效/未知）；保留期与清理。
4. **多 vantage**：至少几个 vantage、如何交叉；部署/配置形态（共享 vantage 对源白名单场景的影响）。
5. **与云侧资产 join**：EIP/NAT/CLB/安全组（`wist-harvest` → atlas）与反代/LB 前置纳入同一张暴露面视图。
6. **展示**：逐端口结果如何展示 `unknown`/`unconfirmed`、证据有效期。
7. **多租户共享灯塔的运维面**：租户 CA 信任锚的下发/轮换、每租户限流/配额、center 服务身份与租户范围。

## 8.1 v1 落地（2026-12-25）

> 注：本节是当天的 interim 实现口径（中心直连灯塔登记）；同日讨论将方向定为「灯塔从中心任务队列拉许可」+ 多 vantage，见 §10；**目标端口选择部分已被 §11 取代**（不再有显式 `probe.ports`，端口由本次调查发现）。

- **目标端口选择（已被 §11 修订）**：~~显式 `probe.ports` 优先；否则从最近一次成功 `exposure` 报告的 `exposure.listeners` 里选非回环 TCP IPv4 端口~~ → 现为：由 agentd 本次暴露面调查从完整本机监听集合发现，随灯塔认领提交；中心接口不接受 `probe` / `ports` 参数；发现 0 个端口时不认领。v1 只开放 `existing_listener`；`test_listener` 保留到后续单独开放。
- **center 侧**：`[light]`（`endpoint` / `environment_id`（缺省 `env-default`）/ center 服务客户端证书与私钥（CA-I，URI SAN `wist://service/wist-center`）/ `ca_file` / `timeout_seconds` / `task_ttl_seconds` / `max_targets`）。`exposure` 下发前登记（许可不预置端口，留空 = 由本次调查发现），成功则把 `probe_id` / `probe_token` 放进命令 payload；无 `[light]` / 无客户绑定 / 无灯塔时跳过并记原因，不阻断本机调查（响应 `light_probe` 说明原因）；管理面接口不接受 `probe` 字段。
- **网关 / gwlinkd**：`probe_id` / `probe_token` 是**通道字段**（不是题面参数）：只校验成对、仅 `exposure`、长度，原样转发给 agentd，不解释范围。
- **agentd 侧**：`[light]`（`endpoint` / `ca_file` / `timeout_seconds`）。带取件号的 `exposure` 调查在本地快照之后调用灯塔 `probe-tasks:claim`，把结果作为可选节 `exposure.reachability` 上报；失败/未配置/灯塔不可访问记 `unknown` 节（**不是 `not_exposed`**）。仍不新增第二套长期凭据。
- **信任锚**：灯塔 `[[identity.tenant_agent_cas]]` 必须信任网关的 agent CA（当前网关默认每台自己签 `agent-ca`，部署侧需让灯塔信任同一把租户 agent CA，或网关 `AGENT_CA_CRT/KEY` 导入同一把 CA）；agentd 仍用既有客户端证书，其 URI SAN 已是 `spiffe://<tenant>/<env>/agent/<id>`。
- **后续**：多 vantage 运维面、报告页面专门渲染 `exposure.reachability`、center 按 `probe_id` 向灯塔对账。（固定端口 `probe` 选项已取消，见 §11。）

## 9. 验收思路（逻辑）

- 一台无公网入口的主机：灯塔回连各发现端口为 `refused/timeout/unknown`，不得出现 `reachable`；展示不得写「未暴露」，而是「未证实可访问」并带覆盖说明。
- 发现端口是本次调查的完整扫描集合（不受报告 `rows` 展示截断影响）；发现 0 个端口时不认领灯塔、记 `unknown`「未执行外部实测」；请求体带 `probe` / `probe.ports` 被拒。
- 一台公网可访问的主机：本机监听快照与灯塔 `reachable` 逐项对上；证据带 vantage/时间/地址族/端口。
- token 发给错误/未登记 agent、或另一台 agent 拿 token 来认领：灯塔拒绝，不产生结果。
- token 重放 / 岗位重试：幂等返回同一结果，不重复探测；过期后拒绝。

## 10. 修订（2026-12-25）：灯塔从中心任务队列拉许可（简单模型）

> 详细方案见 [`exposure-reachability-lighthouse-plan.md`](./exposure-reachability-lighthouse-plan.md)。

- **中心**：维护面向客户的「灯塔任务队列」。发起暴露面调查时，① 把「测 agent X、有效期、取件号、端口上限」写入客户灯塔任务队列（**端口留空 = 由本次调查发现**）；② 给 agentd X 的调查命令带上**客户所有灯塔地址 + 共享互联网灯塔地址**与取件号。
- **灯塔**（共享互联网灯塔、gateway-stack 办公灯塔）：统一作为中心纳管的节点（复用 gateway 的注册 / 认证 / 拉取），出站从中心任务队列拉取发给自己的许可；共享互联网灯塔读各客户中指向 internet vantage 的许可，办公灯塔只读本客户 / 本栈的许可。
- **部署形态**：共享互联网灯塔 = `wist-light-stack`（由 `wist-gateway-stack` 去掉数据面等复制而来），注册时上报灯塔地址 / vantage；办公灯塔 = `wist-gateway-stack` 内集成的 `wist-light`，随栈注册上报地址；探测记录的运维展示统一在 `wist-gateway-web` 的「灯塔探测」页（经网关管理面代理，不再单独部署 `wist-light-web`）。
- **agentd**：不向灯塔取任务；它执行中心下发的暴露面调查任务：先在本地扫描完整监听集合得到发现端口，再按任务里的灯塔地址去各灯塔**关联**（出示既有 agent 身份 + 取件号 + 发现端口）。灯塔核对许可（agent=X、取件号、有效期）后从该连接观测源 IP，按许可上限校验发现端口并探测（不接受许可预置 `targets`），结果返回给 agentd，作为 `exposure.reachability` 按 vantage 写入同一份调查报告。
- **与 §8.1 的关系**：§8.1 的「中心直连灯塔登记 / gateway 本地代登记」是 interim 实现口径，由本节取代；D1 / D2 / D11 按本节修订，D3 / D6 / D12 及端口发现式授权按 §11 修订。
- 灯塔不可访问 / 绑定失败 / 端口被占：任务状态是失败或 `unknown`，不是「未暴露」，也不是「已暴露」。

## 11. 修订（2026-12-26）：端口是发现的（路线 A）

> 本修订取代 §8.1 的固定端口选择，并修改 D2 / D3 / D6 / D12 与 plan 文档对应表述。

**决策：授权到主体 + 上限，端口是本次调查发现的事实。**

1. **授权模型**：中心签发的灯塔许可绑定 `tenant / env / agent / lighthouse / vantage / kind / mode / 有效期 / 取件号 / 端口上限（max_targets）`；`max_targets` 取自中心 `[light].max_targets`，随许可拉取响应下发，灯塔落账并执行（灯塔本地 `probe.max_targets_per_task` 作为安全上限，取两者较小值）。许可里 `ports` 可以为空，表示「由本次暴露面调查发现的 TCP IPv4 非 loopback 监听端口决定」。中心**不再挑选端口、接口不接受固定端口参数**（管理面 `probe` 字段已删除，出现即按未知字段拒绝；开放面从未暴露该参数）。
2. **发现**：agentd 在暴露面调查中从**完整本机监听集合**提取发现端口（TCP IPv4、非 loopback、去重保序），不受报告 `rows` 展示截断（`top`）影响；该发现端口集合不在报告 JSON 额外持久份，只随灯塔认领提交。
3. **提交与探测**：agentd 逐灯塔认领时提交 `{probe_id, token, ports:[发现端口]}`；灯塔**不再兼容**固定端口模式——许可带预置 `targets` 时入账即拒绝；探测目标只来自提交的 `ports`：最多取前 256 个输入端口，去重并跳过 0，再按许可 `max_targets`（与本地安全上限取小）截断，空则拒绝认领。目标 IP 仍只取认证会话观测到的源 IP，只做 TCP 握手即断。
4. **0 个发现端口 / 扫描不可用**：0 个发现端口时 agentd 不认领灯塔（不能记成认领失败），报告写「外部可访问性实测未执行：未发现非回环 TCP IPv4 监听端口」；监听扫描本身不可用或不完整（`exposure.listeners` 不是 `ok`）时同样不认领，但写「监听扫描不可用或不完整，无法确定可测端口」，不得写成「未发现」或「未暴露」。两者状态都是 `unknown`。
5. **安全边界**：agentd 不能改许可（主体 / 上限 / 有效期 / 取件号），不能指定第三方目标 IP、协议或模式，不能向灯塔取任务；只能提交本机发现到的端口。灯塔因此不会成为任意目标 / 任意端口的扫描器，只对认证 agent 自身源 IP 的发现端口做 TCP 握手（短 TTL、限流配额、上限截断）。补充约束：认领请求体上限 8KB、端口输入先截断到 256 再处理，限流先于存储访问；灯塔地址默认只接受 `https://`（明文 `http://` 仅在显式开发开关 `[light].allow_insecure_http = true` 时放行，中心注册与 agentd 认领两侧各自校验）；监听扫描不完整（套接字表部分不可读 / 解析失败，或 macOS 非 root）时 `exposure.listeners` 为 `unknown`，不认领灯塔、结果记 `unknown`（不低估暴露）。
6. **可观测性**：中心授权列表表达授权范围（主体 / 灯塔 / Agent / 状态 / 时间），端口为空时展示「由调查发现」；实际发现端口与逐端口结果在 agentd 调查报告 `exposure.reachability` 和灯塔探测记录中。
7. **发布顺序**：先升级 light-ctrl（接受可选 `ports`、拒绝带预置 `targets` 的许可），再升级中心 / agentd。旧 agentd 依赖许可预置 `targets`，会因许可 target 为空认领失败，因此 agentd 需与 light-ctrl 同步升级；新 agentd 遇旧 light-ctrl 会因 `ports` 未知字段被拒（`deny_unknown_fields`）。

## 12. 修订（2026-12-26）：路径绑定验证（binding，P0）

> 本修订补 §11 的归属缺口：灯塔观测到的源 IP `A` 可能属于 NAT / 代理 / 负载均衡，**不等于** agentd 主机；端口可访问性结果必须带「A 与 agentd 自身关系」的归属状态。

1. **问题**：现状只能证明「认证身份 X 的会话从 A 连到灯塔」，不能证明「连 `A:port` 会到达 X」。NAT / 反代 / 多出口 / CGNAT 下，`reachable` 可能是 A 上的另一个服务（假阳性），也可能因端口转换或 hairpin 不可访问（假阴性）。
2. **机制**：agentd 在认领前从候选端口里挑一个「未占用且不在发现端口里」的端口临时监听（默认优先级 `[443, 80, 8443, 8080]`，`[light].binding_port_candidates` 可改；空 = 关闭；容器非 root 会自动跳过不可绑的低端口并落到 `8443/8080`，需要 `<1024` 时用 root 或 `CAP_NET_BIND_SERVICE`）；生成一次性 nonce（16 字节随机，32 位 hex）随 claim 请求（mTLS）发 `binding: {port, nonce}`；灯塔从认证会话观测到的同一个 A 连 `A:port`，发送 challenge，agentd 回 `OK HMAC-SHA256(nonce, challenge)`；灯塔比对并写入 `ProbeResult.binding: {port, outcome}`。一次调查所有灯塔共用同一个临时监听与 nonce，调查结束即关闭。
3. **结果与归属**：`BindingOutcome = verified | unauthenticated | unreachable | timeout | unsupported`。agentd 报告 `exposure.reachability` 标 `egress_attribution`：
   - `direct_interface`：A 在本机上报地址集合内；
   - `verified_path`：binding `verified`（只证明该验证端口上的 A→agentd 路径）；
   - `reachable_but_unauthenticated`：验证端口 TCP 通但不是 agentd（A 上是别的服务）；
   - `egress_only`：只有出站观测，未验证归属（未执行 / 连不上 / 超时均属此，不得当作「不是 X」）。
4. **边界**：`verified_path` 只覆盖验证端口，不能推出发现端口 P 的映射（端口转换 / 按端口转发未知）；因此报告仍保留同端口假设与 `terminated_at_host=unconfirmed` 提示。验证失败是「不可判定」，不是「未暴露」。
5. **安全**：临时监听短 TTL、最多 8 条连接、单连接 2s 超时、challenge 有界（≤200 字节）、只做 HMAC 应答不做 HTTP/其它协议；只连认证会话观测到的 A；nonce 经 mTLS 下发，避免 A 上别的服务/扫描器假阳性。80/443 会立即被公网扫描打到，客户可用 `[light].binding_port_candidates = []` 关闭或改候选。
6. **发布顺序**：先升级 light-ctrl（`ClaimRequest` 新增可选 `binding`），再升级 agentd（新 agentd 带 `binding` 遇旧 light-ctrl 会因 `deny_unknown_fields` 被 400）；center / gateway 无接口变化。
7. **优先级**：这是暴露面确定的 P0；归属未验证（`egress_only`）时不得把端口可访问性直接说成「主机 X 的端口暴露」，需结合本机地址与客户拓扑确认。

## 13. 修订（2026-12-26）：主机暴露 / 网络暴露分层与网关暴露等级

> 本修订把暴露面拆成**主机暴露**与**网络暴露**两个层次，并让网络暴露带上网关声明的威胁等级；资产风险汇总（主机监听 × 等级 × 实测的 join）由另外的系统实现，本仓库只产出事实与声明。

1. **两个层次**：
   - **主机暴露**（`exposure.listeners`）：本机监听套接字 / 端口事实（谁在听、绑定地址、属主），不依赖外部观测。
   - **网络暴露**（`exposure.reachability`）：灯塔 vantage 从外部 / 办公网回连实测的逐端口结果（`reachable` / `refused` / `timeout` / `unknown`）+ `egress_attribution`（§12），描述「网络侧看不看得见、连得上不上」。
   - 两者在报告中是独立的 finding 节，不做跨节的「危险度」判定（`judged` 仍为 `false`）。
2. **网关声明网络暴露等级**：网关管理面设置网络暴露等级（`GET/PUT/DELETE /api/v1/admin/exposure/settings`，`wist-gateway-web`「节点配置」页；落单例表 `exposure_settings`，`PUT` 只接受 `0..=3`，越界 400；`DELETE` 清除设置）：
   - `0` = 互联网暴露（internet）
   - `1` = 办公网暴露（office）
   - `2` = 受限内网 / 管理网白名单（restricted）
   - `3` = 隔离 / 无入向（isolated）
   - 未设置 = `unknown`（不猜、不默认）。
3. **注入与不可自报**：网关在发起 `exposure` 调查时把 `network_exposure_level` 注入窄参数（仅 `exposure`，其他题目不带）；调用方（管理面 / 开放面）请求体不接受该字段——`LaunchInvestigationRequest` 为 `deny_unknown_fields`，等级只能来自网关管理面设置。同一 `command_id` 的幂等比较含注入后的参数。
4. **报告威胁等级**：agentd 解析 `network_exposure_level`（宽容：`0..=3` 取，其余忽略）后，在每条 `exposure.reachability` finding 上写：
   - `network_exposure_level`：声明的等级数字（未配置时不出现该字段）；
   - `threat_level`：`0→high`、`1→medium`、`2→low`、`3→none`、未配置→`unknown`；
   - `detail` 末尾追加人话「网络暴露等级 Lx（zone，网关声明）；威胁等级 <threat>」（未配置为「未配置（unknown，网关声明）；威胁等级 unknown」）。
   - 这是**声明映射**，不是实测危险判定：`judged` 仍为 `false`；未发现端口 / 扫描不可用 / 灯塔不可访问的 `unknown` 节同样带该标签（不因失败而暗示安全）。
   - `exposure.listeners`（主机暴露）不挂该标签，旧报告形状不变。
5. **脱敏策略**：`investigation/redaction-policy.toml` 的 `finding_keys` 允许 `threat_level` 与 `network_exposure_level`。
6. **不在本仓库**：资产风险汇总 / 主机监听 × 网络等级 × 实测结果的 join 与资产危险分级由另外的系统实现；本设计只保证这两个事实在同一份调查报告中可读、可关联（同 agent、同时间、同端口）。
7. **发布顺序**：gateway 与 agentd 可各自先上——新 gateway 注入的 `network_exposure_level` 被旧 agentd 当未知参数宽容忽略；新 agentd 在未注入时标 `unknown`；light-ctrl / center / gwlinkd 无接口变化。
8. **管理面设置（不重启生效）**：`GET/PUT/DELETE /api/v1/admin/exposure/settings`（`wist-gateway-web`「节点配置」页可改）：`PUT {network_level: 0..3}` 落单例表 `exposure_settings`（越界 400 `exposure_settings_invalid`），`DELETE` 清除设置回到未设置（`threat_level = unknown`）；不落部署配置。发起调查时读取当前设置注入；读设置失败只告警并按未设置处理，不阻断调查。维护员只读，写入需管理员令牌。

## 14. 修订（2026-12-26）：暴露面扩展事实 → Atlas（入库 + 展示）

> 复用 §8 的扩展事实通道（`investigation-surfaces.md` §8），不新增帧类型，不改数据面。

1. **产出**：`exposure` 调查完成时，除 `IVSREP` 报告外再发一帧扩展事实 `wist.extfact.exposure/v1`
   （2026-12-27 起 agentd 产出 v2，新增 `reachability_directions[]` 与逐行 `vantage_network` / `direction`，见 §16；
   消费方同时兼容 v1 / v2）
   （` DSNAP: ` 信封 `schema=atlas.in.extfact.v1`，与报告共用 sink / `seq` 空间）；
   发送失败只记 detail，不回滚已生成的报告。
2. **内容**：`host`（`host_name` + 可选 `machine_id`）、`network_exposure_level?`（§13 声明等级）、
   `threat_level`（声明映射，必须与等级一致；未设置/未测为 `unknown`）、
   `listeners[]`（本次扫描的**完整**监听集合，不受报告 `top` 截断；`proto/address/port/bind_scope/uid?/pids?/process_names?`）、
   `reachability[]`（每个 vantage × `(proto, family, port)` 的实测 `outcome` + `observed_source_ip?` +
   `egress_attribution?` + `binding_outcome?`/`binding_port?`）。闭集与 `wist-contracts` 的
   `ExposureExtendedFact` 同口径。
3. **Atlas 入库**：独立表 `host_exposure_extended_fact`（迁移 `0033`），主键 `host_id`（一台主机一份最新快照）；
   `observed_at` 新者生效（旧事实不覆盖新）；`listeners` / `reachability` 存 JSONB。
   它是观测快照：**不新建主机、不参与 presence / `stale_at` 清扫**；主机定位不到计 `unresolved_extended_fact_count`。
4. **Atlas 展示**：`GET /api/topology/host/{id}` 的 `HostTopologyHttpView` 新增 `exposureFact`
   （未调查过的主机省略该字段）；`wist-atlas-web` 主机档案卡（左栏）展示声明威胁等级 / 网络等级 /
   完整监听摘要 / 逐 vantage 实测结果与归属；并写入 OpenAPI（`HostExposureFactDoc`）。
5. **发布顺序**：**Atlas 先能接收并入库/展示 → agentd 再产出**（旧 agentd 不产出时 Atlas 行为不变；
   旧 Atlas 收到 exposure 帧会因未知 topic 判 permanent 进 rescue，不阻断其它帧）。
6. **失败与未知**：扫描不可用 / 未执行灯塔回连时仍发扩展事实（`listeners` / `reachability` 如实为空，
   `threat_level` 按声明），不得用“空列表”暗示“未暴露”；看板只陈述“上次调查看到了什么”。

## 17. 修订（2026-12-28）：探测窗内本机入站观测（terminated_at_host 确认）

> 目的：`terminated_at_host=confirmed` 在暴露面调查当场从本机侧证据得出，不再事后 join 流量/证据库。

1. **agentd 现场观测**：每次向灯塔 `probe-tasks:claim` 前启动本机入站 SYN 观测（Linux
   `AF_INET / SOCK_RAW / IPPROTO_TCP`，需 root 或 `CAP_NET_RAW`），认领返回后停止；只解析 IPv4/TCP
   头，匹配「目的地址为本机、目的端口在本次提交集合内、纯 SYN（SYN=1, ACK=0）」的入站包，不读/不落
   应用层载荷；窗口内命中去重并封顶，避免异常扫描撑大内存。
2. **报告口径**：仅 `tcp/v4` 且结果为 `reachable` / `refused` 的目标写 `local_inbound`：
   - 命中：`terminated_at_host=confirmed` + `local_inbound=syn_from_<src_ip>:<src_port>`；
   - 未命中：保持 `unconfirmed` + `local_inbound=not_observed`；
   - 平台/权限不支持：保持 `unconfirmed` + `local_inbound=unavailable`，并使 `limits` 明确写明。
   存在 `reachable` / `refused` 时 `detail` 追加「本机入站观测：…」行；全 `timeout` 不追加。
3. **边界**：`confirmed` 只证明 TCP SYN 到达本机（可能由本机反代/端口转发处理），不代表应用层协议或
   业务归属；仍是证据而非安全判定，`judged=false` 不变。扩展事实 v2 暂不新增字段，字段扩张随契约
   联动另行评估。
4. **中英双语（2026-12-28）**：`exposure` 报告（`exposure.listeners` 与 `exposure.reachability`）
   同时给出中文原字段与可选英文字段：finding `title_en?` / `detail_en?` / `hint_en?`、row `note_en?`、
   报告级 `limits_en?` / `verdict_en?`（加性字段，旧消费方忽略即可）；中文字段语义与旧报告完全一致。
   `wist-gateway-web` 英文界面优先展示 `_en`，缺失时回退中文；`limits` / `limits_en` 需一一对应，
   无法配对时省略报告级 `limits_en`。其他调查题目暂仍为中文正文（同机制可按题后续补齐）。

## 16. 修订（2026-12-27）：灯塔侧网段与方向结论进扩展事实（exposure v2）

> 目的：让报告与 Atlas 都能直接回答「与哪个网络之间：可出 / 可入」，而不是只看到灯塔 vantage id。

1. **灯塔侧网段（可选，仅 `internal` 灯塔）**：`wist-light-ctrl` 新增 `[vantage].network`（CIDR，如 `10.168.0.0/24`），
   可选；缺省 / 空 = 旧行为。**不能由容器内网卡自动猜**（容器看到的是 docker bridge）；
   `wist-gateway-stack` 办公灯塔（`kind=internal`）由宿主侧 localize 脚本按默认路由网卡取 IPv4 网段作为初值
   （`LIGHT_NETWORK_CIDR` 环境变量优先，现场可在 `values/*/sys_value.yml` 覆盖；取不到就留空）。
   **互联网灯塔（`kind=internet`，如 `wist-light-stack`）不自动探测、也不接受/上报/展示 `network`**：
   其「侧」就是公网，宿主默认路由网卡通常是云 VPC 私网，不能代表灯塔侧网络；
   light-ctrl / center / agentd 三层均对 `internet` 灯塔忽略该字段（兼容旧配置/历史脏值）。
   注册灯塔节点时随 `network` 上报到中心（旧中心请求体 `deny_unknown_fields`，所以未配置时不上报该键），
   中心存 `lighthouse_nodes.network`（启动幂等 `ALTER TABLE`），下发调查命令的 `lighthouses[]` 带 `network`
   （center / gateway 只做白名单透传并做 CIDR 校验；agentd 也应拒非法值）。
2. **报告展示**：`exposure.reachability` 的 `title` / 结论首句标签变为
   `internal-DAYU01（灯塔侧 10.168.0.0/24 → 本机 10.158.0.10）`；无网段时回落
   `internal-DAYU01（10.168.0.193:19600 → 本机 10.158.0.10）`（endpoint 去 scheme / 末尾 `/`）；
   两者都无时退回仅 vantage 标签（旧任务/旧灯塔兼容）。认领失败无观测源 IP 时显示 `internal-DAYU01（灯塔侧 10.168.0.0/24）`。
3. **扩展事实 v2（`wist.extfact.exposure/v2`）**：契约升版（v1 保留供消费方兼容解析）；
   - `reachability[]` 每条新增可选 `vantage_network?`、`direction?`（稳定 token：`bidirectional` /
     `outbound_only` / `outbound_partial_inbound` / `outbound_inbound_unconfirmed` /
     `outbound_inbound_unmeasured` / `outbound_blocked` / `outbound_tls_failed` / `unknown`）；
   - 顶层新增 `reachability_directions[]`（可选，空省略）：每台灯塔一条方向结论，含
     `vantage_id`、`vantage_kind?`、`lighthouse_id?`、`vantage_network?`、`direction`、
     `observed_source_ip?`、`binding_outcome?`/`binding_port?`、`failure_class?`（认领失败分类闭集
     `config/dns/connect/timeout/tls/http_rejected/response/other`）。**认领失败 / 无目标的灯塔没有逐端口行，
     但方向结论必须能进 Atlas**，所以用顶层列表而不是只挂在行上。
   - agentd 只在 `exposure` 调查产出 v2；Atlas 同时接受 v1 / v2，存 `reachability_directions` JSONB
     （迁移 `0034`，旧 v1 默认空数组），主机拓扑响应/OpenAPI 与前端展示同步新增字段/方向标签。
   - 发布顺序：**中心 + gateway 先支持 `lighthouses[].network` → light-ctrl / stack 再上报 → Atlas 先收 v2 →
     agentd 最后产出 v2**；旧中心/旧 agentd 不识别新字段时按既有 `deny_unknown_fields` / 可选字段兼容口径处理。

## 15. 修订（2026-12-27）：agent 身份证书链与共享灯塔信任锚（A 方案）

> 解决「许可租户是中心客户 ID，而网关 agent 证书 URI SAN 的 tenant 段固定是网关侧 `tenant-default`」造成的
> `identity_mismatch`；同时给共享互联网灯塔一个全客户通用的信任锚。

1. **PKI 层级**：`中心 CA-G → 网关 agent CA（center-signed 中间 CA）→ agent 客户端证书`。
   - 网关本地保留自己的 agent CA 私钥并继续离线签 agent 叶子证书；中心在网关接入后用 CA-G 给这张
     agent CA 公钥签一张中间证书：`CA:TRUE, pathLen:0`、`keyCertSign/cRLSign`、**保留 CSR 的 subject**
     （存量 leaf 的 issuer DN 对得上）、`URI SAN = wist://gateway/<gateway_id>`。
   - 接口：`POST /api/v1/gateway/agent-ca`（网关 mTLS；体 `{csr_pem}`，回
     `{gateway_id, certificate_pem, not_before, not_after, root_certificate_pem}`）。
   - stack 侧 `init-gateway.sh` 生成 `identity/gateway/public/agent-ca.csr.pem`；gwlinkd 周期性送签并
     落 `identity/gateway/public/agent-ca.center.pem`（缺失/临近过期时自动续签）。
   - 网关签发 agent 证书时把 `leaf + 中间 CA` 一起放入 `certificate` 字段（agentd 存整段 PEM、
     mTLS 出示时自动带整条链）；旧叶子证书仍可被自签 agent CA 锚验证（过渡期兼容）。
2. **许可绑定网关**：中心入队灯塔任务时带上 `gateway_id`（目标 agent 所属网关，中心本来就有）；
   灯塔许可队列 JSON 新增 `gateway_id` 字段（`light-ctrl` 先升级以容忍/读取，再升 center）。
3. **灯塔校验**：
   - 共享互联网灯塔只信**中心 CA-G 根**一把锚（配置 `identity.gateway_agent_ca_root_path`；现场把
     中心 `identity/center/gateway-client-ca.pem` 放到 `identity/light/gateway-client-ca.pem`）；
     客户端须带完整证书链；灯塔从中间 CA 的 `wist://gateway/<id>` SAN 取 `gateway_id`，要求等于许可
     `gateway_id`，叶证书 `env/agent_id` 仍要一致。证书里 `tenant-default` 不再参与判断。
   - 办公灯塔（`kind=internal`）：单租户部署，入站 mTLS 已按本栈唯一 agent CA 验链；过渡期旧叶子
     （无中间证书）仍放行，按 env/agent 核对；带链时同样核对 `gateway_id`。
   - 旧许可（无 `gateway_id`）：`internal` 不做 tenant 字符串比对（证书 tenant 恒为 `tenant-default`，
     许可 tenant 是中心客户 ID）；`internet` 仍要求一致。
4. **过渡**：已签发且未到续期窗的 agent 证书只含 leaf；agentd 在续期（≤7 天一次）时拿到带链的
   `certificate`，之后共享灯塔才可验其链。共享灯塔上线前先将网关升级到带 A 方案支持的版本。

## 18. 修订（2026-12-28）：客户外部地址暴露面评估接口契约

> 目的：回答「客户外部 IP 的端口是否暴露」，不再只靠 agentd 出口 IP 的一次回连。
> 依据已定计划：Atlas 投递客户外部 IP → light-stack 扫描外部 IP 开放端口（缓存 1 小时）→
> 暴露面调查探测这些外部 IP:端口，并用本机入站流量确认是否终止在本机。
> 两个既定决策：**(a) 复用 investigation，不新增 `external_exposure` 模块 / 不新增调查题；**
> **(b) Light 节点注册不增加能力声明，默认所有灯塔支持（不加 capability 字段）。**

### 18.1 数据流与归属边界

```
Atlas ──(既有快照 PUT，kind=external-addresses)──> Center
Center ──(既有灯塔许可下发，加 external_addresses/external_target_policy)──> Light
Light  ──(既有 claim 响应，加 external_targets)──> agentd
agentd ──(既有 IVSREP 报告 + extfact)──> 证据 / Atlas
```

- 外部 IP 是**客户级**资产，不是主机级绑定：同一客户多个外部 IP 都可能命中本机，也可能属于客户其他主机；
  报告只出证据，不把外部 IP 直接归给本机。
- `terminated_at_host=confirmed` 只看本机入站 SYN 是否在该目标探测窗口内唯一命中（与 `sharing` 无关）；
  `sharing` 照实标记：`dedicated` 表示该 IP 独占绑定，`shared`（NAT 池 / LB VIP / 共享出口）不推断该 IP
  独占属于本机，但命中本机入站 SYN 时仍可确认「这次连接终止在本机」。
- 灯塔只扫描/探测 Center 下发的、与当前任务 `tenant_id` 对应的外部地址；**agentd 不能指定扫描目标**。

### 18.2 Atlas → Center：客户外部地址快照（复用既有快照接口）

复用 `PUT/GET /api/v1/open/atlas/snapshots/external-addresses?tenant=<cust_id>`
（既有 bearer 鉴权、16MB 上限、ETag / 原子落盘；Center 不解析存储内容）。
`kind` 固定 `external-addresses`，body schema 固定 `wist.external_addresses/v1`：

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

字段与闭集：
- `addresses[].ip`：合法 IPv4（本期只做 IPv4；`family` 仅 `v4`，非 v4 项忽略并计入日志）；
- `kind`：`eip | wan_ip | eni_public_ip | nat_public_ip | load_balancer_vip | unknown`；
- `sharing`：`dedicated | shared | unknown`（缺省 `unknown`）；
- `provider` / `external_ref` / `port_hints` / `port_mappings` 均可选；`port_mappings` 只作本机端口匹配提示，
  不作为「该 IP 属于本机」的证明。
- 快照缺失 / 解析失败 / schema 不符：Center 按「无外部地址」处理并记 warn，不阻断调查；不缓存失败结果。
- `tenant` 只来自 query，body 不再重复携带（避免两处不一致）。
- 管理面另有只读视图 `GET /api/v1/admin/external-addresses?tenant=<cust_id>`，返回原始接收时间 / `observed_at` /
  解析后的 `addresses` / `warnings`；它属于客户外部地址资产视图，不挂在 `exposure` 命名下（不限于暴露面调查）。

### 18.3 Center → Light：灯塔许可载荷（加性可选字段）

`GET /api/v1/gateway/lighthouse/tasks?lighthouse_id=…` 的 `tasks[]` 新增：

```json
{
  "external_addresses": [ /* 同 18.2 的 addresses[]，按策略截断 */ ],
  "external_target_policy": {
    "scan_ttl_seconds": 3600,
    "max_addresses": 16,
    "max_ports_per_address": 64,
    "max_external_targets": 256,
    "port_scan_enabled": true
  }
}
```

- 只在 `kind = internet` 灯塔的许可中下发（办公灯塔 `internal` 不扫公网 IP；旧 payload 不变）。
- `max_external_targets` 是外部 `ip:port` 探测数上限，与任务级既有 `max_targets`（agentd 发现端口目标上限）分别命名、语义独立；
  Center `[light]` 配置键为 `external_scan_ttl_seconds` / `external_max_addresses` / `external_max_ports_per_address` /
  `external_max_targets` / `external_port_scan_enabled`，下发时一一对应到上述字段。
- 值来自 Center 配置与快照；未配置/无快照时两个字段省略（`skip_serializing_if`），老灯塔无感。
- **不新增节点注册能力字段**：Light 节点注册请求/`lighthouse_nodes` 表都不变；
  所有灯塔默认具备该能力，也不做 capability 协商。发布顺序保证旧灯塔不会收到新字段：
  **light-ctrl 先升级 → center 再开始下发**。
- `probe_id / probe_token / mode / max_targets / targets` 等既有字段语义不变；
  `ports` 仍由 agentd 认领时按本机发现提交。

### 18.4 Light：扫描缓存、认领与结果

- `ClaimRequest` **不变**（仍为 `probe_id + token + ports[] + binding?`），agentd 不能指定扫描目标。
- Light 对许可内 `external_addresses` 决定端口来源（按顺序，每个地址只取单一来源）：
  1. `port_scan_enabled=false`：直接用 `port_hints`（去重、按 `max_ports_per_address` 截断，`port_source=atlas_hint`，
     省略 `scan`）；`port_hints` 为空则该地址不进入 `external_targets`（不猜端口）；
  2. 已有未过期扫描缓存（key = tenant + ip，TTL = `scan_ttl_seconds`，默认 3600s）：`port_source=scan_cache`；
  3. 否则按 Light 本地 `[external_scan]` 配置（候选端口集 / 并发 / 超时，有界；无 `enabled` 开关）扫描开放端口并写缓存：
     `port_source=scan_fresh`；扫描不完整记 `scan.state=partial` + `truncated=true`，失败记 `failed`。
  - 有 `port_hints` 时可以作为初始候选，但若 `port_scan_enabled=true` 且无缓存仍按上述流程扫描；
    实际端口来源统一写在 `port_source`。
- 扫描与探测都只对任务内地址执行，受 `max_addresses` / `max_ports_per_address` / `max_external_targets` 截断；
  截断必须显式标 `truncated`，不得静默少测。
- 探测仍只做 **TCP 握手即断**（`side_effect = tcp_handshake_only`），逐目标记录耗时与时间窗，
  用于 agentd 与同一探测窗内的本机入站 SYN 对齐。
- `ProbeResult`（`POST /api/v1/agent/probe-tasks:claim` 响应）新增可选顶层字段 `external_targets[]`：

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
      "results": [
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
      ]
    }
  ]
}
```

- 闭集：`port_source = atlas_hint | scan_cache | scan_fresh`（每个地址只取单一来源，不合并）；
  `scan.state = cache_hit | scanned | partial | failed`（未扫描时省略 `scan`，`port_source=atlas_hint`）；
  `results[].outcome = reachable | refused | timeout | unreachable | unknown`（与既有 `TargetOutcome` 同口径）。
- `started_at` / `finished_at` 为每目标探测时间窗（RFC3339 UTC）；旧 agentd 忽略新增字段。
- 无 `external_targets`（旧灯塔 / 无外部地址 / 扫描失败）时 agentd 按「未执行外部地址实测」处理，
  不写成「未暴露」。

### 18.5 agentd：复用 investigation 的报告与扩展事实

**不新增模块**：类型放 `wist_contracts::investigation` / `investigate_reachability.rs`，
报告仍在 `exposure` 题目与 `wist.investigation.exposure/v1` 报告内完成。

1. **本机入站观测扩展**：认领/探测窗口内的原始套接字观测从「提交端口集合」扩到**全部 TCP 目的端口**
   （源地址仍须非本机、目的地址为本机；只读 IPv4/TCP 头，封顶与去重不变）。
   对外部目标用于捕获端口映射后的本地端口。
2. **新可选节 `exposure.external_reachability`**（同报告、同 `judged=false`；无外部目标时省略）：
   逐行 `label = tcp/v4/<ip>:<port>`，`value = outcome`，`note` 用既有 `key=value; …` 机器串并新增：
   - `external_ip=<ip>`、`external_port=<port>`、`external_kind=<kind>`、`external_sharing=<sharing>`；
   - `port_source=<atlas_hint|scan_cache|scan_fresh>`、`scan_state=<state>`、
     `scanned_at=<ts>`、`scan_expires_at=<ts>`；
   - `local_port=<port|unknown>`：命中入站 SYN 时为 SYN 目的端口；否则有 `port_mappings` 提示时取提示值，
     否则 `unknown`；
   - `terminated_at_host=confirmed|unconfirmed|not_exposed` 与 `local_inbound=syn_from_<src_ip>:<src_port>|not_observed|unavailable`
     （判定规则见 §18.8：源元组或探测信标唯一命中 `confirmed`；多条/不可验证/观测不可用 `unconfirmed`；
     0 条可归属入站 SYN 且观测器可用 `not_exposed`）；
   - 命中方式与诊断：`inbound_match=source_tuple|probe_marker|legacy`、`marker_hops=<n>`、`dscp_cleared=true`。
   - `vantage=…`、`vantage_kind=…`、`lighthouse_id=…`、`observed_source_ip=…`、`latency_ms=…`。
   - 检测到 `reachable` 但无本机入站 SYN 时，detail 明确「该外部地址/端口可访问不等于终止在本机，可能是客户其他主机 / LB / 反代 / NAT」。
3. **扩展事实**：`wist.extfact.exposure` 升 `v3`（`wist-contracts` `EXTFACT_EXPOSURE_SCHEMA_V3`），
   新增可选 `external_reachability[]`（空省略），每条含
   `vantage_id`/`vantage_kind?`/`lighthouse_id?`/`external_ip`/`family`/`kind`/`sharing?`/`proto`/`port`/
   `outcome`/`local_port?`/`terminated_at_host`/`local_inbound?`/`port_source`/`scan_state?`/
   `scan_expires_at?`/`observed_source_ip?`；另附归属证据 `inbound_match?`/`marker_ttl?`/`marker_tos?`/
   `marker_hops?`/`dscp_cleared?`/`inbound_ambiguous?`（见 §18.9）。`validate()` 对 v3 做闭集校验。
   Atlas 需先支持接收 v1/v2/v3（旧 Atlas 收到 v3 按未知 schema 处理，因此发布顺序 Atlas 先于 agentd）。
4. **失败/未知**：无外部地址、扫描失败、灯塔未返回外部结果分别如实写 `unknown` / 省略节，绝不写「未暴露」。
   `limits` 追加非完备性说明（候选端口集有界、扫描缓存有时效、外部 IP 列表可能不全、端口映射未知）。
5. **报告行键不新增顶层键**：沿用 `row_keys`（`label/value/note/note_en/source/mtime/ctime`），
   新增 note token 不需要改 redaction policy；finding id 仍以 `exposure.` 前缀登记。

### 18.6 发布顺序与兼容

1. `wist-contracts`：新增 `ExternalAddress` / `ExternalAddressSnapshot` / `ExternalTargetPolicy` /
   `ExternalTarget` / `ExternalTargetResult` 等类型（**放 `investigation.rs`**）与 `extfact.exposure/v3` 类型；
2. `wist-atlas`：先支持 `v1/v2/v3` 扩展事实，落库/展示 `external_reachability`；
3. `wist-light-ctrl`：`PulledTask` 增加可选 `external_addresses`/`external_target_policy`（`#[serde(default)]`），
   `ProbeResult` 增加可选 `external_targets`，实现外部扫描缓存与探测；
4. `wist-center`：读取 `external-addresses` 快照、入队 `LighthouseTask` 时带外部地址与策略（仅 internet 灯塔）；
5. `wist-agentd`：消费 `external_targets`、全端口入站观测、产出 `exposure.external_reachability` 与 v3 扩展事实；
6. `wist-gateway-web`：`investigationReport.ts` 补 note token 的中英标签与外部地址展示。

- 旧的 `light-ctrl` 的 `PulledTask` 是 `deny_unknown_fields`：Center 只在 `external_addresses` 非空时下发，
  且必须先完成 light-ctrl 升级再让 Center 开始附带；无快照时不带新键，旧灯塔照常工作。
- 不做节点能力声明（按既定决策）；兼容靠字段可选 + 发布顺序。
- 旧的 agentd 对 `ProbeResult` 无 `deny_unknown_fields`，忽略 `external_targets` 不受影响；
  新 agentd 遇旧灯塔（无 `external_targets`）按未执行处理。

### 18.8 修订（2026-12-29）：源元组 + 探测信标（TTL/DSCP）归属与 not_exposed

首版按“源端口精确相等”匹配在 NAT 环境把真实到达也过滤掉，导致所有目标都落到 `unconfirmed`。改为：

1. **agentd → light `probe_marker` 基准**：agentd 每次认领生成随机 `{ttl_base: 190..=205, tos_base: 1..=63}`，
   随 claim 请求体（`ClaimRequest.probe_marker`，可选）发给 light；旧 light 拒收未知字段（400/422）时 agentd
   去掉该字段重试一次，保留向后兼容。
2. **light 逐目标派生信标**：第 i 个外部目标（按计划顺序）`ttl = ttl_base`，
   `dscp = (tos_base + i) % 63 + 1`、`tos = dscp << 2`；探测 socket 上设 `IP_TTL` / `IP_TOS`；
   `results[]` 回传 `source_ip`、`source_port` 与 `probe_marker{ttl,tos}`。
3. **agentd 匹配规则**（同一目标时间窗内，唯一归属全局校验不变）：
   - 规则 1：`hit.src_ip == source_ip && hit.src_port == source_port` → `confirmed`（`source_tuple`）；
   - 规则 2：`1 ≤ probe_marker.ttl − hit.ttl ≤ 64` 且 `(hit.tos & 0xFC) == (marker.tos & 0xFC)` → `confirmed`（`probe_marker`）；
     DSCP 被清零（期望非 0、观测高 6 位为 0）时退回 TTL 匹配并标 `dscp_cleared=true`；
   - 命中 ≥2 条或被他目标共享 → `ambiguous` + `unconfirmed`；
   - 0 条候选、观测器可用、时间窗可验证 → `not_exposed`；观测不可用/时间窗无效 → `unconfirmed`。
4. **报告结论**：全部目标 `not_exposed`（无部分扫描、无未测地址）时标题与结论写“本机无暴露面”；
   扫描已完成且 `open_ports_count=0` 的地址不算“未测”（无开放端口即无暴露面）；
   否则按 confirmed / not_exposed / unconfirmed 计数如实描述。
5. **闭集**：`wist-contracts` `EXTERNAL_TERMINATED_AT_HOST` 与 `atlas-domain`
   `EXPOSURE_TERMINATED_AT_HOST_VALUES` 增加 `not_exposed`。

### 18.9 修订（2026-12-29）：报告正文改「结论 / 证明 / 证伪 / 未决」结构

现场验证（11 个可访问目标、2 个 confirmed、9 个 `not_exposed`）后，报告正文不再只给计数，
而是把「证明 / 证伪」及其证据分开写，供人工复核和 Atlas 展示直接引用：

1. **agentd 报告 `exposure.external_reachability`**：
   - `结论：` 先行：有 confirmed 时写「本机对互联网暴露面：确认暴露 N 个端口（`tcp/v4/ip:port`…）」，
     再给 reachable / confirmed / not_exposed / unconfirmed 计数；全 `not_exposed` 仍写「本机无暴露面」。
   - `证明：` 逐 confirmed 目标：`- 命题：<ip:port> 经 NAT/转发终止在本机（terminated_at_host=confirmed）`
     + `  证据：`灯塔窗口 / 观测源 IP / 目标信标 `ttl/tos（DSCP）` / 本机入站 SYN 源元组 → 本机端口 /
     入站 TTL（跳数 = 信标 TTL − 入站 TTL）、TOS（DSCP）/ 归属依据（`inbound_match`）。
   - `证伪：` 列「命题 + 证据」：
     1. 其余可访问外部 IP:端口 终止在本机（各目标 DSCP + 窗口内 0 条可归属入站 SYN → `not_exposed`，
        可访问 ≠ 终止在本机）；
     2. 源 IP + 源端口可用于归属本机（灯塔源元组 ≠ 本机观测 → NAT 改写，改用信标）；
     3. N 个扫描无开放端口的外部地址存在暴露（`open_ports_count=0`、`truncated=false`）；
     4. 本机其他端口无暴露、且归属已确认到应用层（端口集有界、仅观测 TCP SYN、只出证据不做判定）。
   - `未决：`（有 unconfirmed / 未测地址 / 扫描不完整时出现）：逐目标给无法确认的原因
     （观测器不可用、多条候选或共享、不可验证、outcome 非 reachable）。
   - 行级 `note` 机器串与 `rows` 不变（`note` 已带 `inbound_match` / `marker_hops` / `dscp_cleared`）；
     `detail_en` 同步「Conclusion / Proof / Disproof / Undecided」。
2. **扩展事实（`wist.extfact.exposure/v3`）补归属证据字段**（`wist-contracts` + agentd）：
   `ExposureExternalReachabilityFact` 新增可选 `inbound_match`（闭集 `source_tuple|probe_marker|legacy`）、
   `marker_ttl` / `marker_tos`（灯塔下发信标基准）、`marker_hops`（1..=64）、`dscp_cleared`、
   `inbound_ambiguous`；旧事实缺这些字段仍可读。`atlas-domain` / `atlas-api` 入库时做闭集与范围校验，
   `atlas-app` OpenAPI `ExposureExternalReachabilityDoc` 同步。
3. **Atlas / Atlas Web**：`HostExposureFact.external_reachability[]` 进入主机拓扑响应与前端类型；
   「网络暴露面」卡按判定展示「证明（终止在本机）/ 证伪（未到达本机）/ 未决（无法确认）」，
   `title` 附归属依据与信标跳数（与报告正文同口径）。
4. **gateway-web**：`investigationReport.ts` `classifyDetailLine` 识别 `证明：/证伪：/未决：/证据：`
   与英文 `Proof:/Disproof:/Undecided:/Evidence:`（降一档样式），`- 命题：/- Claim:` 保持正文。
5. **发布顺序**：`wist-contracts`（归属证据字段）→ `wist-atlas`（接收/校验/OpenAPI）→ `wist-agentd`
   （报告正文 + extfact 字段）→ `wist-gateway-web`（详情行样式）→ `wist-atlas-web`（展示）；
   全部字段可选，旧消费方忽略新字段不受影响。

**现场验证记录（2026-12-29，149/193/97 升级后）**：

- 部署版本：center-stack `0.31.11-alpha`（gateway-web `v0.82.3-alpha`）、light-stack `0.4.12-alpha`
  （light-ctrl `v0.8.2-alpha`）、gateway-stack `0.33.11-alpha`、agentd `0.88.5-alpha`、
  field-stack `0.6.92-alpha`（atlas `v0.26.0-alpha`）。
- 任务 `prb_0216b0c9851675abcd8ffa4d6250bf6738f0d1911bac0381586dbd7e26744a62`（灯塔 `internet`，
  观测源 `114.132.225.16`，窗口 `2026-12-29T06:04:38.348Z .. 06:04:40.349Z`）：外部地址 16 个，结果 11 个，
  11 个均 `reachable`；**确认到达本机 2 个**（`114.132.225.16:80` / `:443`，本机入站 SYN
  分别来自 `1.14.157.44:28842` / `:55021`，目标信标 `ttl=199 tos=100（DSCP 25）`，入站 TTL=193
  → 跳数 6，`inbound_match=probe_marker`）；**判定未到达本机 9 个**（`not_exposed`）；无法确认 0 个；
  另 10 个地址 `open_ports_count=0`（`cache_hit`、`truncated=false`，未提交探测）。
- 现场确认 NAT 改写源元组：灯塔源 `172.19.0.3:40461/48023` → 本机观测 `1.14.157.44:28842/55021`，
  报告「证伪：源 IP + 源端口可用于归属本机」条如实列出；「结论 / 证明 / 证伪」正文结构按预期输出
  （Atlas Web 卡片展示待下一次调查入库后人工确认）。

## 18.7 修订（2026-12-28）：Light 周期同步外部地址并后台扫描（修复 claim 冷扫描超时）

首测暴露问题：Light 在 claim 内同步做 16 地址 × 42 端口的冷扫描（concurrency=16、500ms，最坏 ~21s）
超过 agentd 15s 认领超时；client 断开后任务停在 `probing`，报告落到 `class=timeout` 且没有外部 IP。

1. **Center 新增周期同步接口**：`GET /api/v1/gateway/lighthouse/external-addresses?lighthouse_id=<id>`
   （与 tasks 相同的节点 mTLS 认证 + 节点归属校验）。`kind=internet` 返回所有有外部地址快照的客户
   （`tenants[]{tenant_id, observed_at?, received_at?, truncated, addresses[], policy}`，按 `[light]` 策略截断）；
   `kind=internal` 返回空清单（按设计不扫公网）。不新增节点能力声明。
2. **Light 周期同步 + 全量替换**：`[external_scan].sync_interval_seconds`（默认 60s）通过中心 mTLS 客户端拉清单；
   注册表按返回清单全量替换（清单中消失的 IP 停扫并清缓存），仍存在地址保留缓存，由后台扫描按 TTL 刷新。
3. **claim 不再冷扫描**：claim 只读缓存；未命中/过期时快速返回 `external_targets`（含 IP/kind/sharing）
   与 `scan.state = pending`、`results=[]`，并触发异步后台扫描（同一时间只跑一个 tick）。
   新增闭集值 `pending`（`wist-contracts` `EXTERNAL_SCAN_STATES` + light/agentd 消费方）。
   agentd 将 `pending` 视为扫描未完成（`unknown` 证据），不写「未暴露」。
4. **发布顺序**：`wist-contracts`（`pending`）→ `wist-center`（同步接口）→ `wist-light-ctrl`
   （同步 + 后台扫描 + pending 返回）→ `wist-agentd`（展示 pending）。
   现有任务的 `external_addresses` 字段保留作兼容/兜底，不是扫描触发条件。

## 18.10 修订（2027-01-02）：Linux 入站观测改链路层抓包（覆盖 DNAT 到容器的端口）

**现象**：主机有公网 IP、外部可访问探测也看到 443 等端口 `reachable`，但 `external_reachability` 仍判
`terminated_at_host=not_exposed`，标题/结论输出「本机无暴露面」。

**根因**：代理在多数主机上以容器发布端口（`0.0.0.0:443 docker-proxy` 等）。iptables 的 PREROUTING
DNAT 在包进入本机协议栈前就把目的地址改写成容器地址并转发，原来 Linux 侧用的
`AF_INET / SOCK_RAW / IPPROTO_TCP` 只收到**送到本机协议栈**的包副本，于是这类入站 SYN 永远看不到
（或目的地址已不是本机地址），导致 `not_exposed` 的假阴性。

1. **agentd（Linux）**：入站观测改用 `AF_PACKET / SOCK_RAW / ETH_P_IP` 链路层抓包（netfilter / DNAT
   之前取包），剥掉 Ethernet + VLAN 标签后仍按「目的地址为本机地址、纯 SYN、非本机源」过滤；
   覆盖转发到容器 netns 的发布端口。`AF_PACKET` 不可用时退回 `AF_INET` raw 套接字。
2. **时钟偏差（同步修）**：灯塔逐目标 `started_at..finished_at` 是灯塔时钟，本机命中的 `observed_at`
   是本机时钟；可访问目标的窗口只有几毫秒，微小的时钟偏差就会把真实到达的 SYN 挤出窗口并错判
   `not_exposed`。源元组/探测信标（认领内唯一）除目标窗口外，还接受**本机观测窗口**（认领前启动观测
   到认领结束，本机时钟）内的命中；旧灯塔（无信标/源元组）仍只按目标窗口匹配。
3. **口径不变**：`confirmed` 仍只证明 TCP SYN 到达本机（含宿主按端口发布/转发到容器），不代表
   应用层协议或业务归属；`not_exposed` 的判定规则与 `judged=false` 不变。
