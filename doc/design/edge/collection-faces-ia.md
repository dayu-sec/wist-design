# 采集面分层与页面信息架构

> 状态：设计稿（2026-12-04；**scope 契约化已采纳 D4，2026-12-19**）。依据现场反馈「采集面 = 主机面 + 关键服务面（日志/指标）」细化，
> 并把「容器」归为**运行方式**而不是一种面的类别。
>
> **P2 网关实现已落（2026-12-19）**：`service_type → faces` 改读 `service-faces.toml`（无手写映射）；
> `GET /api/v1/admin/hosts/{host_id}/faces` 与 `GET /api/v1/admin/faces/overview` 已接入；
> 载体/服务面按知识库 `content_kind` / `scope` 与就绪度派生。
>
> **D4 口径**：`scope` 进入知识库 `catalog.toml` 与模型闭集，取值统一为
> `host` / `container` / `service_instance`（本文旧稿的 `service` 即 `service_instance`）；
> 授权对象仍是 `agent × family`，`scope` 决定授权单位/页面分区/关键服务映射/选中依据主体。
> §7 的 P1/P2 已实施（catalog 字段、profile 校准、去手写映射）；P3/P4 页面分批跟进。

## 1. 三层模型

| 层 | 回答的问题 | 例子 | 授权单位 |
|---|---|---|---|
| **运行方式（form）** | 这个软件在这台机器上怎么跑起来的 | 主机进程 / systemd / 容器 / k8s | 不是授权对象 |
| **载体面（runtime faces）** | 这个载体上通用采什么 | `HostMetrics`、`ContainerMetrics`、`ContainerWorkload`、系统/安全日志组 | 整机 / 每个容器 |
| **服务面（service faces）** | 这个软件自身在干什么 | `DatabaseMetrics`、`DatabaseService`、`MessageQueueMetrics`、`NetworkService` | 每个服务实例 |

为什么必须分开：同一个 PostgreSQL 容器**既是**关键服务（服务面 `DatabaseMetrics`），
**也是一个容器**（载体面 `ContainerMetrics` + stdout 日志）。合成一层就会重复计数，
而且回答不了两个不同的问题：「这个库 QPS 多少」与「这个容器吃了多少资源」。

```mermaid
flowchart TB
    H[主机] --> F1[运行方式: host]
    H --> F2[运行方式: container]
    F1 --> C1[载体面: HostMetrics / 系统日志组]
    F2 --> C2[载体面: ContainerMetrics / ContainerWorkload]
    F1 --> S1[服务面: 取决于软件 profile]
    F2 --> S2[服务面: 取决于软件 profile]
```

## 2. 术语与判据

- **运行方式**：关键服务实例已有证据可判——`identity.kind = image` 或 `container_id` 存在 →
  `container`；`package` / `executable` / `systemd_unit` → `host`。
- **面的分类**：知识库 `catalog.toml` 的每个 family 增加两个属性（**本期新增**）：
  - `kind`：`logs` | `metrics`（**事件类面也归 `logs`**：`LoginSession` / `CrashPanic` 等不单开 `events`）
  - `scope`：`host` | `container` | `service_instance`（D4；旧称 `service`）
- **就绪度**：沿用知识库单元的 capability readiness（`active` / `draft`）。
  draft 的面可以授权，但不驱动采集（`granted + off`）。
- **可采集**：`就绪 ∧ 可达`。
  - 服务面：还要求实例有宿主端点（内部资源 → 不可采）。
  - 载体面：载体存在即可（容器在跑 / 主机在线）。

## 3. 数据模型（后端）

### 3.1 知识库

```toml
# wist-knowledge/catalog.toml
[[families]]
id       = "DatabaseMetrics"
kind     = "metrics"
scope    = "service_instance"
# …
[[families]]
id       = "ContainerWorkload"
kind     = "logs"
scope    = "container"
```

- 一致性由现有 CI（families.mju ↔ catalog）扩展校验：`kind` / `scope` 也必须是闭集。
- `wist-software-kb/profiles/*` 的 `log_faces` / `metric_faces` 不变，但要按新口径校准
  （现状 `postgresql` 的 `metric_faces = ["HostMetrics"]` 是占位值，应为 `DatabaseMetrics`）。

### 3.2 关键服务视图

实例多两个派生字段（不新增存储）：

```json
{
  "key": "host-1::postgres::55439",
  "runtime": { "form": "container" },
  "faces": [
    { "family": "DatabaseMetrics", "kind": "metrics", "scope": "service",
      "state": "ready", "collectable": true, "grant": "granted" },
    { "family": "ContainerMetrics", "kind": "metrics", "scope": "container",
      "state": "ready", "collectable": true, "grant": "granted" }
  ]
}
```

- `faces` 由 `service_type → product → profile(form) → log_faces/metric_faces`
  加上运行方式对应的载体面拼出；**网关不再手写 `family_for_service_type`**。
- `collectable`（实例级）= 至少一个服务面 `collectable`。

### 3.3 主机采集视图（新）

```
GET /api/v1/admin/hosts/{host_id}/faces
→ { carrier: [ {family, scope, state, collectable, collection} ],
    services: [ {key, service_type, runtime, faces:[…] } ] }
```

按面聚合的全局视图复用现有 content 接口：

```
GET /api/v1/admin/faces/overview
→ [ {family, kind, scope, state, hosts_total, hosts_collecting} ]
```

## 4. 页面信息架构

```mermaid
flowchart LR
    N[导航] --> O[观测: 总览 / 主机指标 / 数据链路 / 日志观测]
    N --> C[采集]
    C --> C1[采集面（新）]
    C --> C2[关键服务（改）]
    C --> C3[采集工作（保留）]
    C --> C4[采集目录（保留）]
    C --> C5[采集授权（收窄）]
    C --> C6[知识库 / 采集指南]
```

### 4.1 采集面（新页）

三个分区，按 `scope` 分组：

| 列 | 说明 |
|---|---|
| 面 | 名称 + `family` id |
| 类型 | 日志 / 指标 |
| 就绪度 | ready / draft（draft 灰显） |
| 平台 | linux / macos |
| 覆盖 | `在采 N 台 · 可采 M 台` |
| 操作 | 「查看主机」→ 过滤后的采集工作；「去授权」→ 采集授权 |

### 4.2 关键服务（改造）

列表按**运行方式**分组（容器运行 / 主机运行），列：

| 列 | 说明 |
|---|---|
| ☑ | 批量选择 |
| 运行方式 | `容器` / `主机`（来自 `runtime.form`） |
| 服务 | 类型 + 「内部资源」徽标；第二行版本 / 镜像 |
| 位置 | 端点；内部资源显示容器名 |
| 授权 | 实例级：`未表态` / `已授权（手动/默认）` / `已拒绝` |
| 服务面 | `指标 DatabaseMetrics（未采）` / `日志 NetworkService（未就绪）` |
| 载体面 | `容器: ContainerMetrics（在采）` 或 `主机: HostMetrics（在采）` |
| 状态 | 仅异常阶段（疑似消失 / 待撤销 / 已撤销） |
| 操作 | 允许 / 禁止 / 恢复默认（sticky） |

批量条与现状一致：`允许采集 / 禁止采集 / 恢复默认`。

### 4.3 主机详情 → 「采集」tab（合并采集工作）

替换现有「采集工作」tab，一张页面回答「这台机器采什么」：

```
主机面   HostMetrics(在采)  系统日志组(5 面/在采)  ApplicationLog(已配 3 目录)
容器面   wist-field-pg (ContainerMetrics 在采, stdout 日志 在采)
         wist-center    (ContainerMetrics 在采, stdout 日志 未开)
服务面   postgres ×4 (DatabaseMetrics 待授权)   nginx (NetworkService 未就绪)
```

每个面可展开看：授权来源、就绪度、实际下发的工作 id、最近错误。

### 4.4 采集授权（收窄）

只保留：**主机面授权**（按面选主机批量）与**调查授权**。
服务面的授权统一走「关键服务」页的实例级动作（避免两个入口）。

### 4.5 采集目录 / 日志观测

不变。`ApplicationLog` 属于主机面（按主机配置目录）；**配置 ≠ 授权**：配置只决定物化哪些单元，授权仍走标准入口（D6 已采纳，2026-12-19）。

## 5. 交互规则

- 授权默认**不采**（内置默认集已清空，见 key-service-collection.md §6.5）。
- 手动 > 默认；批量只作用于当前选中的实例。
- **载体面的授权仍按面一份**（`agent × family`）：容器选择由 `WorkSpec` source 参数的容器选择器表达（容器名/标签/过滤器），`SelectionBasis` 记录选中/排除的容器标识与原因；容器重建后凭容器名重新关联，容器消失不自动撤回授权（2026-12-19 确认）。
- **k8s 本期用 `container` 近似**：`k8s` 不作为独立 `form` 出现，按容器运行处理。
- draft 面：可授权、不驱动，页面上标「未就绪」，不进入「可采集」。
- 内部资源（无宿主端点）：服务面不可采；载体面仍可采（容器指标/日志不依赖发布端口）。

## 6. 与现状的差异

| 现状 | 新设计 |
|---|---|
| 关键服务页把「可采集 + 实际采集」合成一列 | 按**服务面 / 载体面**两行展示，能看到是哪个面在采 |
| `family_for_service_type` 手写 4 个指标类型 | 读 KB profile 的 `log_faces/metric_faces` + 运行方式 |
| 容器面混在「采集工作」里按主机看 | 「采集面」页按 `scope` 分区；主机详情有「采集」tab |
| 采集授权页能授权服务面 | 收窄到主机面 + 调查；服务面走实例授权 |
| 采集工作 tab 是一串 work spec | 按面聚合、可展开看工作明细 |

## 7. 实施阶段

| 阶段 | 内容 | 涉及仓 |
|---|---|---|
| P1 | catalog 加 `kind/scope`；profile 校准；CI 校验 | wist-knowledge / wist-software-kb |
| P2 | 网关：`runtime` + `faces` 派生、去掉手写映射、`/hosts/{id}/faces`、`/faces/overview` | wist-contracts / wist-gateway |
| P3 | 关键服务页（运行方式 + 双面列）；采集面页 | wist-gateway-web |
| P4 | 主机详情「采集」tab 合并采集工作 | wist-gateway-web |

P1/P2 可独立发版；P3 与 P4 可分批。

## 8. 已定口径与开放问题

| # | 问题 | 结论 |
|---|---|---|
| 1 | 事件类面（`LoginSession` / `CrashPanic` …）归 logs 还是单列 events？ | **归 `logs`** |
| 2 | 载体面的授权单位 | **按容器**（每个容器一条） |
| 3 | `k8s` 是否本期纳入 | **不纳入，用 `container` 近似** |

仍开放：

1. `ApplicationLog` 在「采集面」页如何计数：D8 后按 `curated` / `host_config` 来源分别展示；Windows curated 单元计入目录就绪度，host_config 目录按主机配置计数；两者并存时合并选中（2026-12-19 已采纳，未实施）。
2. 容器重建后载体面的授权跟什么走：容器名（部署命名）还是镜像 + 端口组合？
