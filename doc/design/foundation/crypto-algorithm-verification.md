# 密码算法迁移：验证与测试记录

> 日期：2026-12-05
> 环境：本机运行中的 `wist-*` dev 栈（不是生产）
> 目的：在不改动产品代码的前提下，验证 P-384 / P-521 / RSA-4096 的支持面、当前默认协商组、以及关键资产的实际算法。
> 关联评估：[`crypto-algorithm-migration.md`](crypto-algorithm-migration.md)
> 升级计划：[`crypto-security-upgrade-plan.md`](crypto-security-upgrade-plan.md)

---

## 1. 环境与版本

### 1.1 运行中的组件

| 组件 | 镜像 / 版本 |
|---|---|
| gateway | `wist-gateway:v0.64.0-alpha` |
| gateway-web | `wist-gateway-web:v0.51.1-alpha` |
| center | `wist-center:v0.38.0-alpha` |
| center-web | `wist-center-web:v0.32.0-alpha` |
| field-api | `wist-field-api:v0.8.2-alpha` |
| field-web | `wist-field-web:v0.7.0-alpha` |
| evidence | `wist-evidence:v0.6.0-alpha` |
| atlas | `wist-atlas:v0.9.0-alpha` |
| cost | `wist-cost:v0.3.0-alpha` |
| harvest | `wist-harvest:v0.9.0-alpha` |
| ingest-ctrl | `wist-ingest-ctrl:v0.3.2` |
| ingest-web | `wist-ingest-web:v0.2.0` |
| cred / cred-web | `wist-cred` 栈 |
| PostgreSQL | `postgres:16.16`（OpenSSL 3.5.9 / 3.5.7） |
| VictoriaMetrics | `v1.154.0`（当前为明文 HTTP） |

### 1.2 nginx / OpenSSL

| 容器 | nginx | OpenSSL |
|---|---|---|
| gateway-web | 1.31.10 | 3.5.9 |
| center-web | 1.31.10 | 3.5.9 |
| center git-proxy | 1.26.3 | 3.3.0（运行 3.3.3） |
| field-web | 1.31.10 | 3.5.9 |
| ingest-web | 1.31.8 | 3.5.9 |
| cred-web | 1.31.8 | 3.5.9 |
| atlas-web | 1.31.8 | 3.5.9 |

本机 OpenSSL：`3.6.2`。

---

## 2. 证书 / 密钥实测清单

### 2.1 运行栈的 leaf / CA

| 资产 | 文件 | 公钥 | 签名 |
|---|---|---|---|
| 控制中心 CA | `identity/center/control-center.pem` | RSA-4096 | RSA-SHA256 |
| 控制中心服务器 | `identity/center/control-center-server.crt` | RSA-4096 | RSA-SHA256 |
| **CA-G** | `identity/center/gateway-client-ca.pem` | **EC prime256v1 / 256-bit** | **ecdsa-with-SHA256** |
| center cred 服务器 | `identity/center/cred/server.crt` | RSA-2048 | RSA-SHA256 |
| center cred client CA（CA-I） | `identity/center/cred/client-ca.pem` | RSA-3072 | RSA-SHA256 |
| gateway CA | `identity/gateway/public/gateway-ca.crt.pem` | RSA-4096 | RSA-SHA256 |
| agent CA | `identity/gateway/public/agent-ca.crt.pem` | RSA-4096 | RSA-SHA256 |
| gateway admin TLS | `identity/gateway/public/admin-tls.crt.pem` | RSA-2048 | RSA-SHA256 |
| gateway web CA / leaf | `identity/web/public/*` | RSA-4096 / RSA-2048 | RSA-SHA256 |
| field web CA / leaf | `identity/web/public/*` | RSA-4096 / RSA-2048 | RSA-SHA256 |
| cred CA-S / CA-I | `identity/cred/ca-*.crt` | RSA-3072 | RSA-SHA256 |
| cred 服务器 / demo peer | `identity/cred/server.crt`、`identity/demo-peer/server.crt` | RSA-2048 | RSA-SHA256 |
| ingest 管理面 CA / ctrl | `identity/ctrl/tls/*` | RSA-3072 / RSA-2048 | RSA-SHA256 |
| ingest 数据面 CA / server | `identity/ingest/trust/*` | RSA-3072 / RSA-2048 | RSA-SHA256 |
| ingest web | `identity/web/tls/web.pem` | RSA-2048 | RSA-SHA256 |

### 2.2 已确认的 P-256 资产（需要迁移）

| 资产 | 位置 | 说明 |
|---|---|---|
| **CA-G 私钥/证书** | `identity/center/gateway-client-ca.*` | 现场实测 `prime256v1 / 256-bit` |
| **wparse admin 客户端证书** | `identity/station/warparse-admin.crt.pem` | 公钥 P-256，由 RSA CA 签 |
| **field-api cred 服务器证书** | `identity/field-api/cred/server.crt` | 公钥 P-256，自注册产物 |
| **console cred 服务器证书** | `identity/console/cred/server.crt` | 公钥 P-256，自注册产物 |
| gateway 客户端身份 | `identity/gwlinkd/credential.json` | 文件 0600 root，未直接读取；代码路径 `rcgen::KeyPair::generate()` 默认 P-256，且由 CA-G 签 |
| agent / harvest / cred-peer | 运行时代码 | `KeyPair::generate()` 默认 P-256；本次未在运行栈中抓到对应 leaf |

### 2.3 已确认的 Ed25519 资产（需要迁移）

| 资产 | 位置 | 用途 |
|---|---|---|
| cred 授权记录签名钥 | `identity/cred/signing.key`（实测 `ED25519 Private-Key`） | 签 `register` / `revoke` 记录 |
| cred 签名公钥 | `identity/cred/signing.pub`（64 hex） | 分发给验证方 |
| 验证方 issuer 公钥 | `identity/{center,field-api,console}/cred/issuer-signing.pub`（64 hex） | 验证 cred 记录 |
| 知识库签名公钥 | `identity/gateway/public/knowledge-signing.pub.pem`（实测 `ED25519 Public-Key`） | 验证知识包 `.sig` |
| 安装脚本签名钥（遗留） | `identity/gateway/private/install-script-signing-ed25519.pkcs8.pem`（实测 Ed25519） | 代码已无消费者，建议删除 |
| 计划签名 / 审批钥 | 网关 `plan_signing` / `wist-approve` | 本次 dev 栈未启用 plan signing；代码与测试仍为 Ed25519 |

> 结论：当前只存在 **P-256** 和 **Ed25519** 两类需要迁移的资产；没有发现 P-521 或 Ed25519 证书。

---

## 3. TLS 组支持矩阵（运行中端点实测）

测试方法：`openssl s_client -connect 127.0.0.1:<port> -groups <group>`，只看是否能完成握手。

| 端点 | 端口 | P-384 | P-521 | X25519 | P-256 |
|---|---|---|---|---|---|
| nginx gateway-web | 8443 | ✅ | ✅ | ✅ | ✅ |
| nginx center-web | 1443 | ✅ | ✅ | ✅ | ✅ |
| nginx field-web | 8088 | ✅ | ✅ | ✅ | ✅ |
| nginx ingest-web | 18080 | ✅ | ✅ | ✅ | ✅ |
| nginx cred-web | 4444 | ✅ | ✅ | ✅ | ✅ |
| nginx center git-proxy | 18082 | ✅ | ✅ | ✅ | ✅ |
| rustls gateway API | 443 | ✅ | ❌ | ✅ | ✅ |
| rustls center API | 3100 | ✅ | ❌ | ✅ | ✅ |
| rustls ingest-ctrl | 19091 | ✅ | ❌ | ✅ | ✅ |
| wparse ingest 数据面 | 6514 | ✅ | ❌ | ✅ | ✅ |

**结论**：

- **nginx / OpenSSL 三档都支持**（P-384 / P-521 / RSA-4096 的能力面）。
- **rustls / wparse 不支持 P-521 密钥交换**，与源码分析一致。
- 所有端点都支持 P-384，所以“内部链路切 P-384”在能力上可行。

---

## 4. 当前默认协商组（关键）

用 `openssl s_client -trace` 抓服务端 `key_share` 的 `NamedGroup`：

| 端点 | 默认协商组 |
|---|---|
| nginx gateway-web / center-web / field-web / ingest-web / cred-web | **X25519MLKEM768**（混合：ML-KEM + X25519） |
| nginx center git-proxy（nginx 1.26.3 / OpenSSL 3.3.3） | **ecdh_x25519** |
| rustls gateway API | **ecdh_x25519** |
| rustls center API | **ecdh_x25519** |
| rustls ingest-ctrl | **ecdh_x25519** |
| wparse ingest 数据面 | **ecdh_x25519** |

**结论**：

- **所有 Rust 服务当前默认协商的是纯 X25519**，不是 P-384。
- 新 nginx 默认是 **X25519MLKEM768 混合组**；其中 X25519 这一半受经典 ECDLP 影响，但 ML-KEM 是后量子部分。是否满足 NSA 口径需要单独判定。
- 旧 nginx（git-proxy）仍是纯 X25519。
- 因此“支持 P-384”不等于“已经在用 P-384”；迁移必须显式收紧 provider / nginx 配置。

---

## 5. PostgreSQL / 基础设施

| 实例 | `ssl` | `ssl_ecdh_curve` | OpenSSL |
|---|---|---|---|
| center postgres | **off** | prime256v1 | 3.5.9 |
| field pg-DEV-X4 | **off** | prime256v1 | 3.5.9 |
| field cost-pg | **off** | prime256v1 | 3.5.9 |
| atlas postgres（两个） | **off** | prime256v1 | 3.5.7 |

**结论**：

- 当前 DB 流量是**明文**（compose 内网），所以 X25519 暂时不适用。
- 一旦开启 TLS，默认曲线是 **P-256**（`prime256v1`），必须显式改成 `secp384r1`。
- PostgreSQL 16 + OpenSSL 3.5 支持 P-384/P-521/RSA-4096。

VictoriaMetrics 当前是明文 HTTP（healthcheck 用 `http://`），暂不涉及 TLS 组。

---

## 5.1 操作系统 / 运行时依赖

### 结论先行

- **Rust 服务进程不依赖 OS 的 libcrypto**：gateway / center / agentd / gwlinkd / cred / cred-peer / ingest-ctrl / field-api / harvest 都是静态（或 distroless）Rust 二进制，crypto 由编译进去的 `ring` / `aws-lc-rs` 提供。OS 只提供**根证书、时间、熵**。
- **nginx / PostgreSQL 依赖容器内的 OpenSSL 3.x**：P-384 / P-521 / RSA-4096 都支持，但 PostgreSQL 默认曲线是 P-256。
- **栈宿主机脚本依赖 host 的 `openssl` CLI**：P-384 / P-521 / RSA-4096 在 OpenSSL 1.1.1+ / LibreSSL 3.3+ 上都可用；Ed25519 仍要求 **OpenSSL 3.0+**。
- **agent 宿主机不需要 OpenSSL**：安装脚本早已改成 sha256 摘要校验，不再要求 OpenSSL ≥3；静态 musl agent 自带 crypto。
- **OS 级“全局只允许 P-384”不可行**：Docker/containerd 走 Go TLS，不能按组收紧；`ghcr.io` / GitHub 不支持 P-384 KX，会断镜像/制品拉取。

### 按角色拆分

| 角色 | 依赖 | P-384 / P-521 / RSA-4096 结论 |
|---|---|---|
| Rust 服务进程 | 无 OS libcrypto；static/distroless | 由二进制内的 ring/aws-lc-rs 决定；P-384 ✅、RSA-4096 ✅、**P-521 KX ❌**（rustls 不暴露） |
| 容器内 nginx | OpenSSL 3.5.9 / 3.3.3 | 三档都 ✅；需显式 `ssl_ecdh_curve` |
| 容器内 PostgreSQL | OpenSSL 3.5.9 / 3.5.7 | 三档都 ✅；默认 `ssl_ecdh_curve=prime256v1`，需改 |
| 栈宿主机脚本 | host `openssl` CLI | P-384/P-521/RSA-4096 ✅（OpenSSL 1.1.1+ / LibreSSL 3.3+）；`-addext` 需 1.1.1+；Ed25519 需 3.0+ |
| agent 宿主机 | `curl` + `shasum/sha256sum` + systemd/upstart/launchd | 不需要 OpenSSL；旧 curl/OpenSSL 1.0.1e 支持 TLS 1.2 + P-384，但不支持 TLS 1.3 |
| macOS 本机 | `/usr/bin/openssl` = LibreSSL 3.3.6；curl = SecureTransport/LibreSSL；git = Apple Git | P-384/P-521 keygen 实测可用；Ed25519 raw sign 不可用（需 Homebrew OpenSSL 3） |
| Docker / containerd | Go TLS | P-384 支持，但**不能按组强制**；ghcr/GitHub 需要 X25519/P-256 |
| gx / gops | Rust 二进制，macOS 链接 Security.framework | crypto provider 编译在二进制内；OS 只提供根证书 |
| FIPS 模式 | OS/OpenSSL FIPS provider | P-384 / RSA-4096 可用；**Ed25519 非 FIPS 批准**，当前签名链会失败 |
| Linux kernel | 无算法依赖 | 只需熵（getrandom / /dev/urandom）与时间；2.6.32 + 静态 musl 可用 |

### 具体注意点

1. **macOS 的 `openssl` 有两套**：`/usr/bin/openssl` 是 LibreSSL 3.3.6，Homebrew 是 OpenSSL 3.6.2。脚本在 cron / 非交互 PATH 下可能解析到 LibreSSL，导致 Ed25519 相关步骤失败（历史上已经踩过）。迁移到 P-384 后，这一路径会变简单；但 keygen 脚本仍应显式固定 `OPENSSL` 路径。
2. **旧 agent 的 TLS 版本**：CentOS 6.10 / OpenSSL 1.0.1e 只支持到 TLS 1.2。网关如果收紧到 P-384-only，必须保留 TLS 1.2 的 ECDHE-P384 套件，不能只留 TLS 1.3。
3. **macOS 的 curl/git 不走 OpenSSL 配置**：它们分别走 SecureTransport / LibreSSL，`OPENSSL_CONF` 里的 `Curves` 不会生效。要强制 P-384，需要 `curl --curves`（新版本）或代理层控制；`git` 没有通用等价开关。
4. **Docker 镜像拉取**：`ghcr.io` 不支持 P-384 KX（实测），Docker/containerd 也不能按组配置；OS 级别禁用 X25519/P-256 会直接断镜像拉取。
5. **FIPS**：如果客户环境开启 RHEL FIPS，Ed25519 签名（cred / knowledge / plan / approve）当前就不合规；P-384 / RSA-4096 是 FIPS 批准的方向。
6. **容器 root store**：distroless 镜像里的 `ca-certificates` 决定外部 HTTPS 的信任根；私有 CA 走显式文件，不受 OS 根库影响。

### CentOS 6 专项

先分清角色：

- **CentOS 6 不是栈宿主机**。网关 README 的支持矩阵里，栈宿主从 RHEL/CentOS 8+ 起；CentOS 6.10 只作为 **agent 宿主**（upstart + 静态 musl）。
- 栈宿主机的最低要求是 OpenSSL 1.1.1+（`-addext`）；Ed25519 相关脚本还要求 OpenSSL 3.0+。CentOS 6 的 OpenSSL 1.0.1e 两条都不满足，`init-gateway.sh` / `init-web-tls.sh` 会直接失败。
- 如果一定要在 CentOS 6 上跑栈，结论是**不支持**，不是“多装一个 openssl 就行”：Docker/Compose、cgroup、内核、glibc 都是更早的约束。

作为 **agent 宿主**，CentOS 6.10 的情况：

> 本机未成功拉取 `centos:6.10` 镜像（EOL 镜像源不可达），下表基于网关 README 的支持矩阵与 RHEL/CentOS 6.10 的典型包版本；**上线前必须在真实 6.10 主机上复测**。

| 项 | CentOS 6.10 典型值 | 对 P-384 迁移的影响 |
|---|---|---|
| 内核 | 2.6.32（带 backport） | 静态 musl agent 可用；`getrandom` 走 `/dev/urandom` 回退；P-384 不引入新 syscall |
| glibc | 2.12 | agent 用静态 musl，不走 glibc；动态二进制不行 |
| OpenSSL CLI | 1.0.1e | P-384/P-521/RSA-4096 keygen/签可以；`-addext`、Ed25519 不支持；agent 本身不依赖它 |
| curl | 7.19.7（RHEL/CentOS 6 通常链 **NSS**，不是 OpenSSL） | 不支持 TLS 1.3；`--tlsv1.2` 选项可能没有（看 RPM backport）；NSS 3.44 支持 P-384，但必须**真机实测** |
| NSS | 3.44.x（以 `rpm -q nss` 为准） | 支持 TLS 1.2 + P-384；P-521/TLS 1.3 需实测 |
| 服务管理 | upstart | agent 安装脚本已支持；无 crypto 影响 |
| 安装校验 | curl + 内嵌 sha256 | 不要求 OpenSSL ≥3；但 curl 的 TLS 能力是唯一门槛 |

**CentOS 6 agent 的关键结论**：

1. **agentd / harvest 的 crypto 在静态 musl 二进制里**，P-384 密钥生成、mTLS、计划验签都由 ring/aws-lc-rs 完成，**不依赖宿主 OpenSSL**。
2. **真正的风险在 bootstrap 的 curl**：如果网关收紧到 P-384-only，CentOS 6 的 curl/NSS 必须能协商 **TLS 1.2 + ECDHE-P384**。这需要保留 TLS 1.2，不能只留 TLS 1.3。
3. **旧 agent 二进制是 Ed25519 → P-384 切换的长杆**：旧 agentd 只认 Ed25519 attestation，必须先升级到“接受 P-384”的版本，网关才能切签名方；否则 CentOS 6 上的旧 agent 会在切换瞬间全部 fail-closed。
4. **CentOS 6 已 EOL（2020）**：NSS/OpenSSL 不再有安全更新。P-384 迁移不会修复这个事实；建议把 CentOS 6 作为“过渡兼容档”，同时排期淘汰或隔离。
5. **CPU**：CentOS 6 x86_64 通常是 SSE2 基线；确认 agent 构建没有使用 `target-cpu=native`，否则老 CPU 可能非法指令。ring/aws-lc-rs 都是运行时检测。

**建议在真实 CentOS 6.10 上验证的最小清单**：

```sh
uname -r
rpm -q openssl curl nss
curl --version            # 看 TLS 后端与 NSS 版本
curl -v --cacert <ca.pem> https://<gateway>/healthz   # 网关只开 TLS1.2 + P-384 时能否完成
file /usr/local/bin/wist-agentd   # 静态 musl
/usr/local/bin/wist-agentd doctor # 证书/续期/连接自检
```

如果第 3 条 `curl -v` 失败，优先确认：curl 是否支持 TLS 1.2（`--tlsv1.2` 是否存在）、NSS 是否支持 P-384、网关是否只开了 TLS 1.3。

---

## 6. Rust PoC 结果

PoC 位置：`x-topology/.probe/crypto-p384`（临时验证代码，不属于产品仓）。

依赖：`rustls 0.23.47`（ring）、`rcgen 0.13.2`、`ring 0.17.14`。

运行：`cargo run --offline`

结果：

```text
PASS p384-only server + p384-only client -> Some(secp384r1)
server read: peer is incompatible: NoKxGroupsInCommon
PASS p384-only server rejected x25519-only client: received fatal alert: HandshakeFailure
PASS signature sizes: ed25519=64 bytes, ecdsa-p384-fixed=96 bytes
```

验证了什么：

1. `rcgen` + ring 可以生成 **P-384 CA + P-384 leaf**，并由 OpenSSL 验链通过。
2. 自定义 `CryptoProvider { kx_groups = [SECP384R1] }` 可以让 rustls **只协商 P-384**。
3. P-384-only 服务端会拒绝只提供 X25519 的客户端（`NoKxGroupsInCommon`）。
4. Ed25519 → P-384 固定签名，签名长度从 **64 字节变为 96 字节**；协议字段/长度校验需要同步改。

未覆盖：

- P-521：`ring` / rustls provider 不提供 P-521 KX，PoC 无法构造；运行中的 rustls 端点已实测 P-521 握手失败。
- RSA-4096：运行栈的 CA/leaf 已经是 RSA-4096，且 rustls 能完成握手；未单独写 PoC。
- sqlx / aws-sdk：它们各自构造 provider，PoC 未覆盖；属于已知缺口。

---

## 7. 外部依赖实测

本机 OpenSSL 3.6.2，`-groups` 限制客户端组：

| 目标 | P-384 | P-521 |
|---|---|---|
| `s3.amazonaws.com` | ✅ | ✅ |
| `objects.githubusercontent.com` | ✅ | ❌ |
| `registry-1.docker.io` | ✅ | ✅ |
| `pypi.org` | ✅ | ❌ |
| `github.com` | ❌ | ❌ |
| `codeload.github.com` | ❌ | ❌ |
| `ghcr.io` | ❌ | ❌ |

**结论**：

- S3 / Docker Hub 支持 P-384；S3 也支持 P-521。
- **GitHub / codeload / ghcr.io 不支持 P-384 KX**；全局 P-384-only 会断制品、知识包、镜像拉取。
- 因此外部 HTTPS 只能做“P-384 优先 + 例外记录”，不能和内部 mTLS 用同一个强制策略。

---

## 8. 结论与下一步

### 已验证

1. **P-384 能力面是通的**：nginx、rustls、PostgreSQL 16、OpenSSL 3.5+ 都支持；rustls 可以用自定义 provider 强制 P-384。
2. **P-521 不是 Rust TLS 的选项**：所有 rustls / wparse 端点在 P-521-only 客户端下均握手失败。
3. **当前默认不是 P-384**：Rust 服务是纯 X25519；新 nginx 是 X25519MLKEM768；旧 nginx 是纯 X25519。
4. **当前 P-256 / Ed25519 资产是真实存在的**：CA-G、wparse admin leaf、field/console cred server leaf 是 P-256；cred/knowledge/issuer 签名是 Ed25519。
5. **PostgreSQL 当前未开 TLS**，但默认曲线是 P-256，开 TLS 前必须改。
6. **外部 GitHub / ghcr 不支持 P-384**，所以策略必须分级。

### 建议的下一步（仍不改产品代码）

1. 在 `wist-pki` 做一个 **P-384-only provider 的 feature-flag PoC**（不默认启用），先用一个非生产服务验证 gateway↔center、agentd↔gateway 全链路。
2. 给 `sqlx` / `aws-sdk` 做“能否注入 provider”的最小验证；若不能，记录为已知缺口，并评估本地 P-384 终结代理。
3. 在测试栈把 nginx 的 `ssl_ecdh_curve` 改成 `secp384r1`，验证浏览器与 `curl`/`git` 兼容性；观察是否影响 GitHub/ghcr（预计会，需例外）。
4. 在测试栈把 PostgreSQL 的 `ssl_ecdh_curve` 改成 `secp384r1` 并开 `ssl=on`，验证 sqlx 连接。
5. Ed25519 → P-384 先做 **verifier 侧双算法** PoC（`wist-agentd`、`wist-gateway approver_keys`、`wist-auth`），不改签名方。

---

## 9. 复现命令（摘要）

```sh
# 证书算法
openssl x509 -in <cert.pem> -noout -text | rg 'Signature Algorithm|Public Key Algorithm|NIST CURVE|Public-Key'

# 私钥算法
openssl pkey -in <key.pem> -text -noout | head -3

# 端点组支持
openssl s_client -connect 127.0.0.1:<port> -groups secp384r1 </dev/null 2>&1 | rg 'Cipher is|handshake failure'
openssl s_client -connect 127.0.0.1:<port> -groups secp521r1 </dev/null 2>&1 | rg 'Cipher is|handshake failure'

# 默认协商组
openssl s_client -connect 127.0.0.1:<port> -trace </dev/null 2>&1 | rg 'NamedGroup' | tail -1

# nginx / OpenSSL
docker exec <web-container> nginx -V 2>&1 | rg 'nginx version|built with OpenSSL'

# PostgreSQL
docker exec <pg-container> sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -tAc "show ssl; show ssl_ecdh_curve;"'

# Rust PoC
cd x-topology/.probe/crypto-p384 && cargo run --offline
```
