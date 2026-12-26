#!/usr/bin/env bash
# 调查面名单的一致性检查（模型 ↔ contracts 注册表 ↔ agentd ↔ 网关）。
#
# 为什么需要它：调查题面名单的唯一真源是 `wist-contracts/src/investigation.rs` 的
# `INVESTIGATION_TOPICS`（P0/D6）；模型、agentd、网关、中心与 web 都必须与它一致。
# 名单漂移的后果是静默的：页面上少一个题、或者下发后回 `unsupported`。
#
# 规则：
#   * 模型 ↔ contracts 注册表：**必须相等**，不等即退出码 1（P0 后的单一真源）。
#   * 模型 ↔ agentd：**必须相等**（agentd 从 contracts 注册表派生）。
#   * 模型 ↔ 网关：**必须相等**（网关从 contracts 注册表派生）。
#
# 用法（各仓并排检出时）：
#   scripts/check-investigation-surfaces.sh [agentd 路径] [gateway 路径] [web 路径] [contracts 路径]
#   # 默认 ../wist/wist-agentd、../wist/wist-gateway、../wist/wist-gateway-web、../wist/wist-contracts
#   # （wist-design 与 wist/ 平级）
#
# 退出码：0 = 模型与注册表一致（agentd/网关/web 差异只打印）；1 = 模型与注册表不一致；2 = 环境不完整。
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
AGENTD=${1:-"$ROOT/../wist/wist-agentd"}
GATEWAY=${2:-"$ROOT/../wist/wist-gateway"}
WEB=${3:-"$ROOT/../wist/wist-gateway-web"}
CONTRACTS=${4:-"$ROOT/../wist/wist-contracts"}
MODEL="$ROOT/jumo/model/static/control/module/agent/investigation/items.mju"
REGISTRY="$CONTRACTS/src/investigation.rs"

fail=0
pass() { printf 'PASS  %s\n' "$*"; }
bad() { printf 'FAIL  %s\n' "$*"; fail=1; }
note() { printf '      %s\n' "$*"; }

if [ ! -f "$MODEL" ]; then
  printf 'ENV   模型不存在: %s\n' "$MODEL"
  exit 2
fi

# variant 的取值 → 协议 id（Accounts → accounts）。
# 协议 id 是**契约**（命令 params、finding.id 前缀、审计、历史报告），
# 所以命名约定的机械转换只做默认值，例外在这里显式列出。
# 注意：必须带换行 —— 下一个环节按行收 id，不带换行会拼成 `diskloadaccounts…`。
to_id() {
  case "$1" in
    # 面 id 带连字符（`telemetry-health`），而它的节前缀是 `telemetry.`。
    TelemetryHealth) printf 'telemetry-health\n'; return ;;
    # 面 id 带连字符（`weak-passwords`）；节前缀也是 `weak-passwords.`。
    WeakPasswords) printf 'weak-passwords\n'; return ;;
  esac
  printf '%s' "$1" | sed -E 's/([a-z0-9])([A-Z])/\1_\2/g' | tr '[:upper:]' '[:lower:]'
  printf '\n'
}

# 从 variant 体里取取值：跳过 `meta { … }` 块与 `//` 注释，按空白切词。
model_ids() {
  awk '
    /^variant InvestigationSurface \{/ { inside=1; next }
    inside && /^\}/ { inside=0 }
    inside {
      line=$0
      sub(/\/\/.*/, "", line)
      if (line ~ /^[ \t]*$/) next
      if (line ~ /^[ \t]*meta[ \t]*\{/) { meta=1; next }
      if (meta && line ~ /^[ \t]*\}/) { meta=0; next }
      if (meta) next
      print line
    }
  ' "$MODEL" |
    tr -s ' \t' '\n' |
    sed '/^$/d' |
    while read -r case_name; do to_id "$case_name"; done |
    sort -u
}

# 从源码里取题面列表的取值。三种写法都要支持：
#   agentd / 网关：直接引用 contracts 的 `INVESTIGATION_TOPIC_IDS`（返回注册表 id）；
#   agentd 旧写法：&[TOPIC_DISK, TOPIC_LOAD, …]（先取常量名，再回查各自的字符串）；
#   web 写法：`export const INVESTIGATION_TOPICS = [...]`（字面量）。
code_ids() {
  local file=$1
  [ -f "$file" ] || return 1
  if grep -q 'INVESTIGATION_TOPIC_IDS' "$file"; then
    printf '%s\n' "$registry"
    return 0
  fi
  local block names
  # 结束条件写成“以 `]` 开头的行”：agentd / 网关是 `];`，web 是 `] as const;`。
  # 用 `/];/` 在 web 上匹配不到，会一路读到文件尾，把正文里的字符串也当成 id。
  block=$(awk '/(const|export const) (TOPICS|INVESTIGATION_TOPICS)/{inside=1} inside{print} inside && /^\]/{exit}' "$file")
  names=$(printf '%s\n' "$block" | grep -oE 'TOPIC_[A-Z0-9_]+' | sort -u)
  if [ -z "$names" ]; then
    printf '%s\n' "$block" | grep -oE '"[a-z0-9_-]+"' | tr -d '"' | sort -u
    return 0
  fi
  while read -r name; do
    [ -z "$name" ] && continue
    sed -n "s/^pub const $name: &str = \"\([a-z0-9_-]*\)\";.*/\1/p" "$file"
  done <<<"$names" | sort -u
}

model=$(model_ids)
if [ -z "$model" ]; then
  bad "模型里没解析出任何调查面（variant InvestigationSurface 写法变了？）"
  exit 1
fi

# ── 模型 ↔ contracts 注册表（必须一致：单一真源）────────────────────
if [ ! -f "$REGISTRY" ]; then
  printf 'ENV   注册表不存在: %s\n' "$REGISTRY"
  exit 2
fi
registry=$(awk '/const INVESTIGATION_TOPICS_ARRAY/{inside=1} inside{print} inside && /^\];/{exit}' "$REGISTRY" |
  sed -n 's/^[[:space:]]*id: "\([a-z0-9-]*\)",.*/\1/p' | sort -u)
if [ -z "$registry" ]; then
  bad "注册表里没解析出任何调查题面（INVESTIGATION_TOPICS 写法变了？）"
else
  if [ "$model" = "$registry" ]; then
    pass "模型 ↔ contracts 注册表一致（$(printf '%s' "$model" | tr '\n' ' ')）"
  else
    bad "模型 ↔ contracts 注册表不一致"
    diff <(printf '%s\n' "$model") <(printf '%s\n' "$registry") |
      sed -E 's/^</  仅在模型:/; s/^>/  仅在注册表:/' | sed '/^[0-9-]/d'
  fi
fi

# ── 模型 ↔ agentd（P1 已收敛：严格）────────────────────────────────
agentd_file="$AGENTD/src/investigate.rs"
if [ -f "$agentd_file" ]; then
  agentd=$(code_ids "$agentd_file")
  if [ "$model" = "$agentd" ]; then
    pass "模型 ↔ agentd 一致"
  else
    bad "模型 ↔ agentd 不一致"
    diff <(printf '%s\n' "$model") <(printf '%s\n' "$agentd") |
      sed -E 's/^</  仅在模型:/; s/^>/  仅在 agentd:/' | sed '/^[0-9-]/d'
    note "迁出题面应走各自通道；旧题面只能作弃用 alias，不得回写进 TOPICS。"
  fi
else
  printf 'SKIP 找不到 agentd（%s）\n' "$agentd_file"
fi

# ── 模型 ↔ 网关（P2 已收敛：严格）──────────────────────────────────
gateway_file="$GATEWAY/src/api/investigations.rs"
if [ -f "$gateway_file" ]; then
  gateway=$(code_ids "$gateway_file")
  if [ "$model" = "$gateway" ]; then
    pass "模型 ↔ 网关一致"
  else
    bad "模型 ↔ 网关不一致"
    diff <(printf '%s\n' "$model") <(printf '%s\n' "$gateway") |
      sed -E 's/^</  仅在模型:/; s/^>/  仅在网关:/' | sed '/^[0-9-]/d'
    note "加题时先改 contracts 注册表；网关 / agentd 已派生，web 名单随后随发布跟进。"
  fi
else
  printf 'SKIP 找不到网关（%s）\n' "$gateway_file"
fi

# ── 模型 ↔ web（只报告：web 跟网关一起发布，可能落后一个周期）────────
# 前端唯一词表在 `src/lib/investigationTopics.ts`（授权页与调查页都从这里取）。
web_file="$WEB/src/lib/investigationTopics.ts"
if [ ! -f "$web_file" ]; then
  printf 'SKIP 找不到 web（%s）\n' "$web_file"
elif [ -z "$registry" ]; then
  printf 'SKIP 缺少注册表，无法比对 web\n'
else
  web_ids=$(code_ids "$web_file")
  web_missing=$(comm -23 <(printf '%s\n' "$model") <(printf '%s\n' "$web_ids"))
  web_extra=$(comm -13 <(printf '%s\n' "$model") <(printf '%s\n' "$web_ids"))
  if [ -z "$web_missing" ] && [ -z "$web_extra" ]; then
    pass "模型 ↔ web 一致"
  else
    [ -n "$web_missing" ] && printf 'WARN web 缺少题面：%s\n' "$(printf '%s' "$web_missing" | tr '\n' ' ')"
    [ -n "$web_extra" ] && printf 'WARN web 多出旧题面：%s\n' "$(printf '%s' "$web_extra" | tr '\n' ' ')"
    note "P5 菜单拆分前 web 仍会保留旧题面；加题时先改 contracts 注册表，web 名单随后跟进。"
  fi
fi

exit "$fail"
