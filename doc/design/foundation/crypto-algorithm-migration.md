# 密码算法迁移评估：P-256 / Curve25519 / EdDSA → P-384 / RSA-4096

> 状态：评估稿（2026-12-05）
> 适用：wist 体系（center / gateway / agentd / gwlinkd / ingest-ctrl / cred / cred-peer / field-api / harvest / knowledge / approve）
> 结论先行：**内部 mTLS 与签名体系可以迁到 P-384（必要时 RSA-4096），但不能在全体系“一刀切 P-384-only”** —— 外部依赖（GitHub / ghcr.io 等）不支持 P-384 密钥交换；P-521 在 rustls 栈上不可用于 TLS KX。
> 实测记录：[`crypto-algorithm-verification.md`](crypto-algorithm-verification.md)
> 升级计划：[`crypto-security-upgrade-plan.md`](crypto-security-upgrade-plan.md)

---

## 1. 背景与口径

按 2026-12 的外部通告与 NSA 口径（二手来源，待一手材料确认）：

- **不安全 / 需迁移**：使用 P-384、P-521 之外的椭圆曲线算法（含密钥交换与签名），以及 EdDSA（含 Ed25519）。
- **允许**：P-384、P-521；RSA-4096（Mozilla 口径）；对称与哈希（AES-GCM、SHA-2、HMAC-SHA256）不受这条影响。
- **Chrome 2027-03-15 公告**：只影响 Chrome 根库里的公共 CA；wist 自建 web 证书是私有 CA（RSA），不直接受该策略影响。但若现场替换成公网证书，需另行核对链路。

本评估把以下内容视为“必须重新审视”：

1. 所有 **P-256** 身份与 CA（上一版已列）
2. 所有 **Ed25519** 签名（计划审批、agent 执行证明、凭据授权记录、知识库内容包）
3. 所有 TLS 的 **X25519 / P-256 密钥交换**（rustls、reqwest、nginx、数据库、Kafka、S3 等）

> 注意：这不是“椭圆曲线全死”。P-384/P-521 仍被批准；但对现有部署而言，**P-256、X25519、Ed25519 三种已铺开的曲线都要换**。

---

## 2. 影响面（代码级）

### 2.1 P0：Ed25519 签名链

| 位置 | 用途 | 备注 |
|---|---|---|
| `wist/wist-contracts/src/action_plan.rs:19` | `ATTESTATION_ALGORITHM_ED25519` | 协议常量，需要新增 `ecdsa-p384-sha384` |
| `wist/wist-gateway/src/infra/plan_signing.rs:18,67,171` | 网关签发执行计划 attestation | Ed25519 私钥在网关 |
| `wist/wist-agentd/src/exec/attestation.rs:10,137` | agent 验签执行计划 | 文件头明确“**不做多算法协商，不是 ed25519 就拒**” |
| `wist/wist-approve/src/signing.rs:12,63,107,150` | 审批人本地签名 | 私钥不出审批人机器 |
| `wist/wist-gateway/src/api/approver_keys.rs:163,295-303` | 网关验收审批人签名 | 只认 Ed25519 SPKI |
| `wist/wist-auth/src/signing.rs`、`wist/wist-auth/src/credential.rs:41,151,420` | cred 授权记录签名/验签 | 公钥是裸 32 字节；签名固定 64 字节 |
| `wist/wist-cred` 的 `gen-pki.sh:130`、`init-cred.sh:124` | 生成 cred 签名钥 | 需要重新分发 `signing.pub` |
| `wist/wist-knowledge/scripts/gen-signing-key.sh:23`、`package.sh:259-275` | 知识库内容包 `.sig` | 网关会验签，属于供应链入口 |
| `wist/wist-gateway/src/app/knowledge.rs:483-495` | 网关验知识包签名 | 只认 Ed25519 |
| `wist/wist-validate/src/action_plan.rs:131-134` | 校验 attestation 算法 / 签名长度 | 需要接受 P-384 的 96 字节签名 |
| `wist/wist-gateway/docker/init-gateway.sh:14` | 遗留安装脚本 Ed25519 私钥 | 已无消费者，应删除并销毁 |

**为什么是 P0**：这一组保护的是“这条命令 / 这个包 / 这条授权是不是被批准过”。Ed25519 可伪造 = 审批绕过、供应链投毒、权限提升，比“冒充一个 agent”更接近根信任。

### 2.2 P0：X25519 TLS 密钥交换

代码里没有显式写 X25519，它是 rustls 的默认首选组：

- `wist/wist-pki/src/tls.rs:18-24` 安装 `ring::default_provider()`
- rustls 0.23 的 ring provider 默认 KX 组：`[X25519, SECP256R1, SECP384R1]`
- rustls 0.23 的 aws-lc-rs provider 也只暴露这三组（**没有 P-521**）
- `reqwest` 0.13 优先使用进程默认 provider；没有安装时回落到 `aws_lc_rs::default_provider()`，同样以 X25519 为首
- `wist-agentd` 的 `telemetry/metrics/kafka_auth.rs:550`、`doctor.rs:2137` 自己安装 aws-lc-rs provider
- 各 nginx 配置没有 `ssl_ecdh_curve`，OpenSSL 默认同样包含 X25519

受影响链路：agentd↔gateway、gwlinkd↔center、gateway↔ingest、cred↔X、浏览器↔web、Rust 服务↔S3/GitHub/DB/Kafka。

### 2.3 P0/P1：P-256 身份与 CA

| 位置 | 用途 |
|---|---|
| `wist/wist-center/src/infra/gateway_ca.rs:178,268` + `wist-center-stack/scripts/init-center.sh:134` | **CA-G**（网关身份根） |
| `wist/wist-gwlinkd/src/identity.rs:23` | 网关客户端身份 |
| `wist/wist-agentd/src/state_store/client_identity.rs:74` | agent 客户端身份 |
| `wist/wist-harvest/crates/harvest-app/src/gateway.rs:410` | harvest worker 身份 |
| `wist/wist-cred-peer/src/init.rs:339` | 验证方 X 的服务器身份 |
| `wist/wist-pki/src/ca.rs:124` | 默认 CA 生成 |

现场实证：`wist-ops/work-alpha/.../identity/center/gateway-client-ca.pem` 是 `prime256v1 / 256 bit`。

### 2.4 当前仍安全（按本口径）

| 资产 | 算法 |
|---|---|
| 网关 CA / agent CA / web CA / 控制中心 CA | RSA-4096 |
| 网关 admin TLS / web 叶 | RSA-2048 |
| cred 的 CA-S/CA-I | RSA-3072 |
| field / ingest web TLS | RSA |
| 管理面 token | 不透明 token + SHA-256 |
| RegistToken | HMAC-SHA256 |

> RSA-2048 不在 Mozilla 点名的“暂时安全”清单里（只点了 RSA-4096）。短期可用；长寿命 CA 建议 RSA-4096。

---

## 3. 依赖与基础设施支持矩阵

### 3.1 Rust crates（当前锁定版本）

| 组件 | P-384 | P-521 | RSA-4096 | 结论 / 备注 |
|---|---|---|---|---|
| ring 0.17.14 | ✅ ECDSA + ECDH | ❌ | ✅ 签名/验签（无 RSA keygen） | P-384 可用；P-521 不可用 |
| aws-lc-rs 1.19.0 | ✅ | ✅ 签名/验签 | ✅（含 keygen） | P-521 在库层可用 |
| rustls 0.23.46（ring provider） | ✅ KX + 证书验签 | ❌ | ✅ 证书验签 | 默认 KX：X25519 / P-256 / P-384 |
| rustls 0.23.46（aws-lc-rs provider） | ✅ KX + 证书验签 | ⚠️ 证书验签可用，**TLS KX 不可用** | ✅ | provider 只导出 P-256/P-384/X25519 |
| rustls-webpki 0.103 | ✅ | ✅（仅 aws-lc-rs；ring 不可） | ✅ | 证书算法支持 |
| rcgen 0.13.2（ring） | ✅ 生成 + 签 | ❌ | ✅ 用已有 RSA key 签；❌ 生成 | 当前默认后端 |
| rcgen 0.13.2（aws-lc-rs） | ✅ | ✅ | ✅（2048/3072/4096） | 需要切 feature |
| reqwest 0.13.5 | ✅（取决于 provider） | ⚠️ 取决于 provider；无 P-521 KX | ✅ | 优先用进程默认 provider |
| sqlx 0.9.x | ✅ | ⚠️ 无 P-521 KX | ✅ | **硬编码自己的 provider，不读进程默认；无 kx_groups API** |
| aws-smithy-http-client 1.5.1 / aws-sdk-s3 1.x | ✅ | ⚠️ 无 P-521 KX | ✅ | 自定义 CryptoProvider 在 `aws_sdk_unstable` 后面，稳定版不可用 |
| x509-parser | ✅ | ✅ | ✅ | 只解析，不限制算法 |

**关键事实**：

1. **P-521 不能用于 Rust TLS 的密钥交换**。rustls 的 ring/aws-lc-rs provider 都只暴露 `X25519 / SECP256R1 / SECP384R1`。
2. **P-521 签名**：ring 不支持；aws-lc-rs 支持，rustls-webpki 的 aws-lc-rs 后端支持。若必须 P-521，需要把相关 crate 的 crypto backend 统一切到 aws-lc-rs。
3. **RSA-4096**：签名/验签/证书链都支持；但 **Rust 里的 RSA keygen 只有 aws-lc-rs 或 OpenSSL CLI**，ring 不能生成 RSA key。agent 本地生成密钥的场景用 P-384 更省事。
4. **provider 碎片化**：gateway/center 装 ring，agentd 的 kafka/doctor 装 aws-lc-rs，cred/harvest/artifact/evidence/atlas/cost 依赖 reqwest 默认 provider，sqlx 和 aws-smithy 又各建各的。**没有一个进程级开关能统一限制 KX 组**。

### 3.2 基础设施 / 外部服务

| 组件 | P-384 | P-521 | RSA-4096 | 说明 |
|---|---|---|---|---|
| nginx:alpine / nginx:1.26-alpine（OpenSSL 3） | ✅ | ✅ | ✅ | 需显式 `ssl_ecdh_curve`；镜像应钉版本 |
| PostgreSQL 16 / 16.16（OpenSSL 3） | ✅ | ✅ | ✅ | `ssl_ecdh_curve` 默认是 `prime256v1`，需改为 `secp384r1`；当前栈大概率未开 TLS |
| VictoriaMetrics v1.154.0（Go） | ✅ | ✅ | ✅ | 当前栈是明文 HTTP；若开 TLS，Go 支持三种曲线，但组配置不易暴露 |
| Kafka（客户侧，Java 11+） | ✅ | ✅ | ✅ | 需要 `jdk.tls.namedGroups=secp384r1`（或包含 P-521） |
| S3（AWS） | ✅ 实测 | ✅ 实测 | n/a（RSA 证书） | `s3.amazonaws.com` 用 `-groups secp384r1` / `secp521r1` 均握手成功 |
| COS（腾讯云） | 待实测 | 待实测 | 待实测 | 需现场验证 |
| GitHub `github.com` | ❌ 实测 | ❌ 实测 | n/a | `-groups secp384r1` / `secp521r1` 均 handshake failure |
| `codeload.github.com` / `ghcr.io` | ❌ 实测 | ❌ 实测 | n/a | 同上，P-384-only 会断 |
| `objects.githubusercontent.com` | ✅ 实测 | ❌ 实测 | n/a | P-384 可用，P-521 失败 |
| `registry-1.docker.io` | ✅ 实测 | ✅ 实测 | n/a | |
| `pypi.org` | ✅ 实测 | ❌ 实测 | n/a | |
| 浏览器（Chrome / Firefox / Safari） | ✅ | ✅ | ✅ | 服务端限制组后，现代浏览器可协商 P-384 |
| 本机 OpenSSL 3.6.2 | ✅ | ✅ | ✅ | keygen 已验证 |
| macOS 自带 LibreSSL | 大概率 ✅ | 大概率 ✅ | ✅ | 现场需复测；Ed25519 raw sign 已经要求 OpenSSL 3 |
| AWS KMS / ACM PCA | ✅ ECC_NIST_P384 | ✅ ECC_NIST_P521 | ✅ RSA_4096 | 其他云 / HSM 待确认 |

> 实测命令与结果见 §7。CDN/区域不同结果可能不同，现场需复测。

### 3.3 结论：不能“全体系 P-384-only”

- **内部 mTLS**：可以严格 P-384-only。
- **S3**：服务端支持 P-384；但 aws-sdk 稳定版无法限制客户端 KX 组，实际可能仍协商 X25519。
- **GitHub / ghcr.io**：**不支持 P-384 密钥交换**。如果全局禁用 X25519/P-256，网关拉制品、拉知识包、拉镜像、`wist-approve` 安装等都会失败。
- **P-521**：Rust TLS 不可用；只有 nginx/OpenSSL、Go、Java 等路径可用。

因此建议按“**分级 profile**”迁移，而不是一个全局开关。

---

## 4. 建议的目标 profile

| Profile | 场景 | 允许的算法 | 说明 |
|---|---|---|---|
| A. 内部 mTLS | agentd↔gateway、gwlinkd↔center、gateway↔ingest、cred↔X | KX：P-384；证书：P-384/RSA-4096；签名：P-384/RSA-4096 | 严格模式；禁止 X25519/P-256/Ed25519 |
| B. 内部签名 | 计划 attestation、审批、cred 记录、知识包 | P-384（优先）或 RSA-4096 | 先双算法过渡，再关 Ed25519 |
| C. 浏览器 web | 各 web 入口 | 证书：RSA-4096/P-384；KX：P-384/P-521 | nginx 限制组；保留 RSA 证书兼容性 |
| D. 外部 HTTPS | S3/COS、GitHub、镜像源、pypi | 跟随对端；P-384 优先 | 不能强制 P-384-only；记录例外并做补偿（摘要校验、来源固定） |

---

## 5. 迁移顺序

### 工作流 1：TLS KX（先做“能力”，再收紧策略）

1. 在 `wist-pki` 或新 crate 提供统一的 `CryptoProvider` 工厂：
   - `kx_groups = [SECP384R1]`（内部 profile）
   - `signature_verification_algorithms` 只允许 ECDSA P-384 + RSA（内部 profile）
2. 各二进制启动时安装该 provider，再创建任何 reqwest/rustls client；移除分散的 `ring::default_provider()` / `aws_lc_rs::default_provider()` 安装。
3. nginx：`ssl_ecdh_curve secp384r1;`；反向代理上游加 `proxy_ssl_conf_command Curves secp384r1;`（OpenSSL 3）。
4. 处理不能注入 provider 的路径：
   - `sqlx`：硬编码 provider，无 kx_groups API。短期靠**服务端**限制组（PostgreSQL `ssl_ecdh_curve='secp384r1'`、MySQL/Kafka 对应配置）；长期考虑 patch/vendor sqlx 或用本地 P-384 终结代理。
   - `aws-sdk-s3`：稳定版不能自定义 provider；短期接受“S3 可能协商 X25519”，或用本地终结代理；长期等 SDK 暴露稳定 API。
   - `aws-smithy` 的 `CryptoMode::Custom` 在 `aws_sdk_unstable` 后面，不能直接用于发布版。
5. 用两端日志/抓包验证协商组确实是 `secp384r1`。

### 工作流 2：Ed25519 → P-384（最敏感）

顺序必须是“**验证方先支持双算法，签名方再切，最后删 Ed25519**”：

1. `wist-contracts` 增加 `ecdsa-p384-sha384`
2. `wist-validate`、`wist-agentd` attestation 验签支持 P-384（保留 Ed25519 直到车队升级完）
3. `wist-gateway`：`PlanSigner` 支持 P-384；`approver_keys` 支持 P-384 SPKI、指纹、key_id
4. `wist-approve` 支持生成/使用 P-384 密钥
5. `wist-auth`：`CredentialEntry` 增加 `signature_algorithm`（默认 `ed25519` 兼容旧记录）；`issuer_public_keys` 改为 `{alg, key}`；`wist-cred`、`wist-center`、`wist-cred-peer`、`wist-ingest-ctrl`、`wist-field-api` 一起升级
6. `wist-knowledge`：签名脚本改 P-384；`.sig` 增加算法标识或新增 `.sig.v2`；重新签所有已发布包，更新每个栈的 `knowledge-signing.pub.pem`
7. 轮换审批人密钥、cred issuer 密钥；从网关移除旧 Ed25519 approver key；删除遗留 install-script Ed25519 私钥
8. 最后关闭 Ed25519 验签

**最长的一根杆是 agent 车队**：旧 agentd 明确拒绝非 Ed25519 的 attestation，必须先把 agent 升到“接受 P-384”的版本，网关才能切签名算法。

### 工作流 3：P-256 → P-384

- CA-G：`init-center.sh` 改 `secp384r1`；`GatewayCa::generate` 改 P-384
- gwlinkd/agentd/cred-peer/harvest：keygen 改 P-384
- agentd/harvest 续期当前复用旧钥，需要增加“续期换钥 + 原子落盘”
- 旧 P-256 证书加入 denylist；CA-G 按 `wist-ingest-ctrl/docs/design/data-plane-mtls.md` 的多根顺序或硬切重入网

---

## 6. 不要做的事

1. **不要在全体系直接关掉 X25519/P-256**：会断 GitHub、codeload、ghcr.io 等外部依赖（已实测）。
2. **不要在 Rust TLS 里规划 P-521**：rustls 没有 P-521 KX 组；除非换 TLS 栈或改 crypto backend。
3. **不要在 verifier 还没升级时让签名方切 P-384**：agentd 会 fail-closed，计划全部被拒。
4. **不要只改一个 `default_provider()`**：sqlx、aws-smithy 会绕过进程默认 provider。
5. **不要把 P-384 当成“永久安全”**：NSA 只批准 P-384/P-521；如果后续 ECDLP 进展到 384 位，需要再次评估。

---

## 7. 验证方法（建议写进 CI / 现场检查）

```sh
# 1) 检查服务端协商组（内部 mTLS / nginx）
openssl s_client -connect <host>:<port> -groups secp384r1 -servername <sni> </dev/null 2>&1 \
  | rg 'Server Temp Key|Cipher is|handshake failure'

# 2) 检查证书算法
openssl x509 -in <cert.pem> -noout -text \
  | rg 'Signature Algorithm|Public Key Algorithm|NIST CURVE|Public-Key'

# 3) 检查 nginx 实际 OpenSSL 与曲线支持
docker run --rm <nginx-image> nginx -V 2>&1 | tr ' ' '\n' | rg 'openssl|TLSv1.3'

# 4) 检查 PostgreSQL
psql -c "show ssl_ecdh_curve;"

# 5) 检查 Kafka（Java）
#   -Djdk.tls.namedGroups=secp384r1
```

本机 2026-12-05 实测（OpenSSL 3.6.2）：

| 目标 | `-groups secp384r1` | `-groups secp521r1` |
|---|---|---|
| `s3.amazonaws.com` | ✅ TLS 1.3 | ✅ TLS 1.3 |
| `objects.githubusercontent.com` | ✅ TLS 1.3 | ❌ handshake failure |
| `registry-1.docker.io` | ✅ TLS 1.3 | ✅ TLS 1.3 |
| `pypi.org` | ✅ TLS 1.3 | ❌ handshake failure |
| `github.com` | ❌ handshake failure | ❌ handshake failure |
| `codeload.github.com` | ❌ handshake failure | ❌ handshake failure |
| `ghcr.io` | ❌ handshake failure | ❌ handshake failure |

---

## 8. 待确认

1. **NSA 一手材料**：P-521 是“允许”还是“某些场景必须”？RSA-2048 是否仍可接受？
2. **P-521 的合规要求**：如果必须，Rust TLS 栈无法满足，需要提前决定换 TLS 终结层或 crypto backend。
3. **外部依赖**：GitHub/ghcr 的 P-384 不可用是否可接受例外？S3/COS 是否要求强制 P-384？
4. **存量规模**：多少 agent/网关/审批人/知识包/cred 记录需要重签或重分发？
5. **故障窗口**：Ed25519 → P-384 期间是否允许双算法共存？如果 NSA 认为 Ed25519 可伪造，窗口应尽量短。
6. **突破性质**：签名伪造还是私钥恢复？这决定 CA-G 是“双根过渡”还是“硬切重入网”。
7. **现场 OS / FIPS**：是否有 RHEL FIPS 模式？是否有 CentOS 6.10 / OpenSSL 1.0.1e 的旧 agent 宿主？这会影响 TLS 1.2 保留与 Ed25519 的可用性。

---

## 9. 附：当前锁定版本（抽样）

| 仓 | rustls | ring | aws-lc-rs | rcgen | webpki | reqwest | sqlx |
|---|---|---|---|---|---|---|---|
| wist-gateway | 0.23.46 | 0.17.14 | 1.19.0 | 0.13.2 | 0.103.17 | 0.13.5 | 0.9.1 |
| wist-agentd | 0.23.46 | 0.17.14 | 1.19.0 | 0.13.2 | 0.103.17 | 0.13.5 | 0.9.1 |
| wist-center | 0.23.46 / 0.21.12 | 0.17.14 | 1.18.2 | 0.13.2 | 0.103.16 / 0.101.7 | 0.13.5 | 0.9.0 |
| wist-cred | 0.23.46 | 0.17.14 | 1.19.0 | 0.13.2 | 0.103.16 | 0.13.5 | — |

> `wist-center` 同时存在 rustls 0.21（aws-smithy legacy 路径），说明 S3 客户端与主服务的 TLS 栈并不统一，收紧策略时要分别验证。
