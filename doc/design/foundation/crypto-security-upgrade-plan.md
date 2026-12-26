# wist 密码算法安全升级计划

> 版本：v0.1（2026-12-05）
> 范围：P-256 / Curve25519(X25519) / EdDSA(Ed25519) → **P-384**（必要时 **RSA-4096**）
> 关联文档：
> - 评估：[`crypto-algorithm-migration.md`](crypto-algorithm-migration.md)
> - 实测：[`crypto-algorithm-verification.md`](crypto-algorithm-verification.md)
>
> 本计划假设 NSA 口径成立：**P-384/P-521 之外的 ECC（含 P-256、X25519）与 EdDSA 均需迁移**。若一手材料范围不同，按 §11 决策点调整。

---

## 1. 目标与成功标准

### 1.1 目标

1. **身份**：所有内部 mTLS 身份与 CA 不再使用 P-256；CA-G、agent、gateway、harvest、验证方 X 全部落到 P-384（或 RSA-4096）。
2. **密钥交换**：内部 TLS 不再依赖 X25519/P-256；统一协商 P-384。
3. **签名**：计划 attestation、审批、cred 授权记录、知识库内容包不再使用 Ed25519；迁到 P-384（或 RSA-4096）。
4. **外部兼容**：对不支持 P-384 的外部依赖（GitHub / ghcr.io 等）建立**明确例外**与补偿控制，不因“全局 P-384-only”断供。
5. **可验证**：每一阶段都有可重复的验证门禁，不靠“配置看着对”。

### 1.2 成功标准（硬门禁）

| 项 | 标准 |
|---|---|
| 内部 mTLS 证书 | 100% 为 P-384 或 RSA-4096，无 P-256 |
| 内部 TLS KX | 100% 协商 `secp384r1`；trace 中不出现 `ecdh_x25519` / `secp256r1` |
| 新签名 | attestation / approve / cred / knowledge 新产物 100% 为 P-384；Ed25519 验签关闭 |
| CA-G | 新 CA-G 为 P-384；旧 P-256 CA-G 已从所有信任库移除 |
| Agent 覆盖率 | ≥ 99% 的在线 agent/harvest 已升级到“接受 P-384”的版本 |
| 外部例外 | 有清单、有 owner、有补偿控制、有到期日 |
| Chrome 截止 | 2027-03-15 前完成内部迁移；外部证书单独核对 |

---

## 2. 安全 profile（不要全局一刀切）

| Profile | 场景 | 允许算法 | 策略 |
|---|---|---|---|
| **A. 内部严格** | agentd↔gateway、gwlinkd↔center、gateway↔ingest、cred↔X | KX：P-384；证书/签名：P-384 或 RSA-4096 | 禁止 X25519/P-256/Ed25519 |
| **B. 内部签名** | attestation、approval、cred 记录、knowledge 包 | P-384 优先；RSA-4096 备选 | 先双算法，后关 Ed25519 |
| **C. 浏览器入口** | 各 web / git-proxy | 证书 RSA-4096/P-384；KX P-384/P-521 | nginx 收紧组；保留 RSA 证书兼容 |
| **D. 外部兼容** | GitHub、ghcr.io、部分第三方 | 跟随对端，P-384 优先 | 允许 X25519/P-256；用摘要/来源固定补偿 |

> 关键：**Profile D 不是“忘了改”**，而是经过批准的例外。所有例外必须登记在 §9。

---

## 3. 现状基线（来自实测）

| 项 | 现状 |
|---|---|
| CA-G | **P-256**（`prime256v1 / 256-bit`） |
| 内部 rustls/wparse 默认 KX | **ecdh_x25519** |
| 新 nginx 默认 KX | **X25519MLKEM768**（混合） |
| 旧 nginx git-proxy | **ecdh_x25519** |
| P-256 leaf | wparse admin、field/console cred server |
| Ed25519 | cred signing、issuer-signing、knowledge signing、legacy install-script |
| PostgreSQL | `ssl=off`，默认 `ssl_ecdh_curve=prime256v1` |
| Rust TLS P-521 | **不可用**（rustls provider 不暴露） |
| 外部 P-384 | S3/PyPI/DockerHub 可用；**GitHub/ghcr 不可用** |
| CentOS 6 | 仅 agent 宿主；旧 curl/NSS 的 TLS1.2 + P-384 待真机验证 |

---

## 4. 目标架构

### 4.1 统一 crypto provider

新增/收敛一个共享入口（建议 `wist-pki::crypto` 或新 crate `wist-crypto`）：

```text
CryptoProfile::InternalStrict
  kx_groups = [SECP384R1]
  signature_algorithms = [ECDSA_P384_SHA384, RSA_PSS/PKCS1 (3072/4096)]
  no X25519 / P-256 / Ed25519

CryptoProfile::ExternalCompat
  kx_groups = [SECP384R1, X25519, SECP256R1]   // 仅用于外部 HTTPS
  signature_algorithms = 兼容对端
```

要求：

- 每个二进制**启动时只安装一次**，在任何 reqwest/rustls client 创建之前。
- 移除分散的 `ring::default_provider()` / `aws_lc_rs::default_provider()` 安装。
- `sqlx` / `aws-sdk-s3` 不能注入 provider 的路径，单独登记为缺口（§8）。

### 4.2 算法与密钥

| 资产 | 目标 |
|---|---|
| CA-G | P-384（或 RSA-4096） |
| agent / gwlinkd / harvest / cred-peer | P-384 |
| gateway/center/ingest 服务器证书 | RSA-4096 保留，或 P-384 |
| attestation / approval / cred / knowledge | P-384（fixed 96-byte）或 RSA-4096 |
| web 证书 | RSA-4096/P-384；避免 P-256 |

### 4.3 协议变更

- attestation：`algorithm` 增加 `ecdsa-p384-sha384`；签名长度 64 → 96 字节。
- cred 记录：增加 `signature_algorithm`（默认 `ed25519` 兼容）；`issuer_public_keys` 改为 `{alg, key}`。
- knowledge `.sig`：增加算法标识或新增 `.sig.v2`；网关双格式解析。
- approve key：key_id 前缀 `ecdsa-p384-<fp>`。

---

## 5. 工作分解（WBS）

### Phase 0：治理、冻结、盘点（2026-12-08 ~ 2026-12-19）

| ID | 任务 | 产出 |
|---|---|---|
| P0-1 | 确认一本材料与范围（P-521 是否必须、RSA-2048 是否可接受） | 决策记录 |
| P0-2 | **冻结新 P-256/Ed25519/X25519 用法**：新增代码必须走 profile | 评审 checklist |
| P0-3 | 资产盘点：CA/leaf/签名钥/知识包/cred 记录/agent 数量 | 清单 + owner |
| P0-4 | 建立例外登记表（GitHub/ghcr/CentOS 6/FIPS） | 例外表 |
| P0-5 | 建立验证脚本（证书算法、TLS 组、签名算法） | CI / runbook |

**退出条件**：范围、例外、owner、验证脚本就绪。

---

### Phase 1：TLS KX 收紧 + 基础设施（2026-12-22 ~ 2027-01-22）

| ID | 任务 | 代码/配置 |
|---|---|---|
| P1-1 | 实现 `CryptoProfile` 与 provider 工厂 | `wist-pki/src/tls.rs` 或新 crate |
| P1-2 | 各二进制安装 InternalStrict provider；移除分散安装 | gateway/center/agentd/gwlinkd/cred/cred-peer/ingest-ctrl/field-api/harvest/artifact/evidence/atlas/cost/approve |
| P1-3 | nginx 全部加 `ssl_ecdh_curve secp384r1` | gateway/center/field/ingest/cred web + git-proxy |
| P1-4 | 反向代理上游加 `proxy_ssl_conf_command Curves secp384r1` | 中心 git-proxy、ingest web→ctrl |
| P1-5 | PostgreSQL：如需 TLS，`ssl=on` + `ssl_ecdh_curve=secp384r1` | center/field/atlas/cost |
| P1-6 | sqlx / aws-sdk provider 能力评估 | 缺口登记或本地终结代理 |
| P1-7 | 外部 Profile D：GitHub/ghcr 例外 + S3/PyPI/DockerHub 验证 | 例外表 |
| P1-8 | 验证：`s_client -groups` + `-trace` 全矩阵 | 验证报告 |

**退出条件**：内部 Rust 服务与 nginx 的默认协商组为 P-384；外部例外有记录。

---

### Phase 2：Ed25519 双算法（verifier 先行）（2027-01-05 ~ 2027-02-15）

| ID | 任务 | 代码 |
|---|---|---|
| P2-1 | `wist-contracts` 增加 `ecdsa-p384-sha384` | `action_plan.rs` |
| P2-2 | `wist-validate` 接受 P-384/96 字节 | `action_plan.rs` |
| P2-3 | `wist-agentd` 接受 P-384 attestation；保留 Ed25519 | `exec/attestation.rs`、`config/agent_config.rs` |
| P2-4 | `wist-gateway` approver key 支持 P-384 SPKI/指纹/key_id | `api/approver_keys.rs` |
| P2-5 | `wist-approve` 生成/使用 P-384 | `src/signing.rs` |
| P2-6 | `wist-auth` 增加 `signature_algorithm` 与 `{alg,key}` | `signing.rs`、`credential.rs` |
| P2-7 | `wist-cred`/`center`/`cred-peer`/`ingest-ctrl`/`field-api` 支持 P-384 记录 | 各仓 |
| P2-8 | `wist-knowledge` P-384 签名 + 网关双格式验签 | `scripts/*`、`app/knowledge.rs` |
| P2-9 | 双算法测试向量 + 负向测试 | 各仓 tests |

**退出条件**：所有 verifier 同时接受 Ed25519 与 P-384；agent 车队升级完成 ≥ 99%。

---

### Phase 3：签名方切换（2027-02-01 ~ 2027-02-28）

| ID | 任务 | 备注 |
|---|---|---|
| P3-1 | cred issuer key 换 P-384；重签/重推所有记录 | 更新 `issuer-signing.pub` 格式 |
| P3-2 | knowledge signing key 换 P-384；重签所有包 | 更新所有栈 `knowledge-signing.pub.pem` |
| P3-3 | 审批人密钥换 P-384；移除旧 Ed25519 approver key | 网关存储清理 |
| P3-4 | 网关 `PlanSigner` 切 P-384 | 前提：agent 已升级 |
| P3-5 | 删除遗留 install-script Ed25519 私钥 | 无消费者 |
| P3-6 | 关闭 Ed25519 验签（按 profile） | 需安全负责人批准 |

**退出条件**：新产物 100% P-384；Ed25519 验签关闭；审计日志可证。

---

### Phase 4：P-256 → P-384 身份轮换（2027-02-01 ~ 2027-03-05）

| ID | 任务 | 备注 |
|---|---|---|
| P4-1 | 新 CA-G（P-384） | `init-center.sh` + `GatewayCa::generate` |
| P4-2 | 信任库加入新 CA-G：center、ingest `client_ca`、git-proxy | 多根过渡或硬切 |
| P4-3 | gwlinkd 换 P-384 并重入网/续期 | 每网关 30 天证书 |
| P4-4 | agentd/harvest 续期换钥（P-384） | 当前复用旧钥，需改 |
| P4-5 | cred-peer / field-api / console 重新 enroll | X 服务器证书 |
| P4-6 | wparse admin / 其他 P-256 leaf 轮换 | 排期 |
| P4-7 | 旧 P-256 证书 denylist / 吊销 | gateway agent denylist、center registry |
| P4-8 | 移除旧 CA-G | 所有网关完成后再删 |

**退出条件**：无 P-256 内部证书；旧 CA-G 不再被信任。

---

### Phase 5：清理与审计（2027-03-01 ~ 2027-03-14）

| ID | 任务 |
|---|---|
| P5-1 | 内部 provider 移除 X25519/P-256/Ed25519（外部 profile 保留） |
| P5-2 | 清理磁盘旧钥匙/证书/包；更新 contract 导出 |
| P5-3 | `stackcheck` 增加算法断言（CA-G/leaf/sig） |
| P5-4 | 全量审计：证书、TLS trace、签名算法、agent 覆盖率 |
| P5-5 | 外部例外复核与到期日 |
| P5-6 | Chrome 2027-03-15 前最终检查 |

---

## 6. 顺序约束（必须遵守）

```text
P0 冻结/盘点
  ├─> P1 TLS KX（可与 P2 并行）
  └─> P2 verifier 双算法
        └─> agent 车队升级 ≥99%
              └─> P3 签名方切 P-384
                    └─> 关闭 Ed25519

P1 ──> P4 CA-G 轮换（需要网关重入网）
P4-1/2 可先做；P4-3 依赖新 CA-G 与信任库
P5 依赖 P1/P2/P3/P4 全部完成
```

**不能反过来的三件事**：

1. 不能先让签名方切 P-384，再升级 agent（旧 agent 会 fail-closed）。
2. 不能在所有网关续期完成前删旧 CA-G。
3. 不能在全体系强制 P-384-only 后再拉 GitHub/ghcr 镜像。

---

## 7. 验证与门禁

### 7.1 每阶段门禁

| 阶段 | 门禁 |
|---|---|
| P0 | 例外表、owner、验证脚本 |
| P1 | 内部端点 `-groups secp384r1` 成功；默认 trace 为 `secp384r1`；外部例外清单 |
| P2 | 双算法测试向量；agent 覆盖率 ≥99%；无 Ed25519 验签回归 |
| P3 | 新产物 100% P-384；Ed25519 验签关闭；审计日志 |
| P4 | 无 P-256 证书；旧 CA-G 移除；denylist 生效 |
| P5 | 全量审计通过；Chrome 证书检查 |

### 7.2 自动化

- CI：证书算法断言、`s_client -groups` 矩阵、签名算法单元测试。
- `stackcheck`：CA-G/leaf/sig 算法检查（当前只查存在性）。
- 运行时：记录 negotiated group / cert alg / signature alg；内部路径出现 P-256/X25519/Ed25519 告警。

---

## 8. 已知缺口与处理

| 缺口 | 影响 | 处理 |
|---|---|---|
| `sqlx` 硬编码 provider，无 `kx_groups` | DB TLS 不能客户端强制 P-384 | 服务端设 `ssl_ecdh_curve=secp384r1`；或 patch/vendor；缺口登记 |
| `aws-sdk-s3` 稳定版不能自定义 provider | S3 可能协商 X25519 | 服务端 P-384 可用；客户端缺口登记；必要时本地终结代理 |
| rustls 无 P-521 KX | 不能做 P-521 TLS | 统一 P-384；P-521 需求走 OpenSSL/nginx 终结或换栈 |
| GitHub/ghcr 不支持 P-384 | 全局 P-384-only 会断供 | Profile D 例外；摘要/来源固定；到期复核 |
| CentOS 6 旧 curl/NSS | bootstrap 可能不支持 P-384/TLS1.2 | 保留 TLS1.2；真机验证；排期淘汰 |
| FIPS | Ed25519 非 FIPS 批准 | P-384/RSA-4096；FIPS 环境禁 Ed25519 |

---

## 9. 例外登记表（模板）

| ID | 依赖 | 算法现状 | 例外原因 | 补偿控制 | Owner | 到期 |
|---|---|---|---|---|---|---|
| EX-1 | GitHub / codeload | 仅 X25519/P-256 | 对端不支持 P-384 | 制品 sha256/签名、来源固定 | 平台 | 2027-Q2 |
| EX-2 | ghcr.io | 仅 X25519/P-256 | 对端不支持 P-384 | 镜像 digest、私有 registry 镜像 | 平台 | 2027-Q2 |
| EX-3 | CentOS 6 agent | 旧 curl/NSS | 存量机队 | TLS1.2 + P-384；隔离；淘汰计划 | 运维 | 2027-Q4 |
| EX-4 | sqlx DB TLS | provider 固定 | 依赖限制 | 服务端曲线限制；网络隔离 | 平台 | 待评估 |

---

## 10. 风险登记

| ID | 风险 | 等级 | 缓解 |
|---|---|---|---|
| R1 | CA-G P-256 私钥可恢复/可伪造 | P0 | 立即冻结新签；尽快换 CA-G；硬切或短窗口双根 |
| R2 | 旧 agent 在 P-384 attestation 切换时 fail-closed | P0 | 先升级车队；双算法窗口；灰度 |
| R3 | 外部 GitHub/ghcr 断供 | P1 | Profile D 例外；本地镜像/缓存 |
| R4 | sqlx/aws-sdk 不能强制 P-384 | P1 | 服务端限制/代理；风险接受 |
| R5 | P-521 合规要求 | P1 | RSA-4096 或 OpenSSL 终结；决策点 |
| R6 | CentOS 6 EOL / 旧 NSS | P1 | 真机验证；TLS1.2；淘汰 |
| R7 | CA-G 轮换操作失误导致网关离线 | P0 | Runbook、备份、分批、回滚 |
| R8 | P-384 性能下降 | P2 | 压测；可接受则继续 |

---

## 11. 决策点

| ID | 决策 | 影响 |
|---|---|---|
| D1 | 突破是“签名伪造”还是“私钥恢复”？ | 决定 CA-G 双根窗口是否可接受 |
| D2 | P-521 是否强制？ | 强制则 Rust TLS 栈需换/终结 |
| D3 | GitHub/ghcr 例外是否接受？ | 不接受则无法拉取外部制品 |
| D4 | CA-G 硬切还是双根过渡？ | 硬切需网关重入网；双根有安全窗口 |
| D5 | Ed25519 双算法窗口多长？ | 影响 agent 车队升级与风险 |
| D6 | CentOS 6 淘汰日期？ | 影响 bootstrap 兼容与例外到期 |

---

## 12. 建议时间表

| 时间 | 里程碑 |
|---|---|
| 2026-12-08 ~ 12-19 | P0 完成；冻结新 P-256/Ed25519/X25519 |
| 2026-12-22 ~ 2027-01-22 | P1 TLS provider + nginx/PG；外部例外登记 |
| 2027-01-05 ~ 2027-02-15 | P2 verifier 双算法；agent 车队升级 ≥99% |
| 2027-02-01 ~ 2027-02-28 | P3 签名方切 P-384；重签 cred/knowledge/approval |
| 2027-02-01 ~ 2027-03-05 | P4 CA-G/leaf P-256 → P-384；旧根下线 |
| 2027-03-01 ~ 2027-03-14 | P5 清理、审计、Chrome 最终检查 |
| 2027-03-15 | Chrome 公共 CA 截止 |
| 2027-Q2 | 外部依赖复核；GitHub/ghcr 例外到期 |
| 2027-Q4 | CentOS 6 淘汰目标 |

> 如果 D1 判定为“私钥可恢复”，立即把 P1/P4 压缩为紧急窗口，P2/P3 并行推进。

---

## 13. 责任分工（建议）

| 角色 | 负责 |
|---|---|
| 安全负责人 | 口径、例外、D1/D5 决策、最终验收 |
| 平台/基础设施 | P1 provider、nginx/PG、sqlx/S3 缺口、外部例外 |
| 网关/中心研发 | P2/P3/P4 代码与协议变更 |
| Agent 研发 | agentd/harvest 双算法与换钥 |
| 运维/交付 | CA-G 轮换、网关重入网、agent 车队升级、CentOS 6 |
| QA | 双算法向量、TLS 矩阵、回归 |

---

## 14. 交付物

1. `CryptoProfile` 实现与测试。
2. 各仓 P-384 支持 PR 与兼容测试。
3. CA-G 轮换 runbook（含回滚）。
4. Agent 车队升级 runbook。
5. 外部例外登记表。
6. 最终审计报告（证书、TLS trace、签名算法、覆盖率）。
