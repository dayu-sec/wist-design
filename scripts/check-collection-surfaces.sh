#!/usr/bin/env bash
# 采集面 / 单元词表与全轴一致性检查（模型 ↔ 知识库 ↔ contracts ↔ web ↔ software-kb）。
#
# 为什么需要它：采集正交化的值在知识库（`catalog.toml`）、形状在 contracts/模型；
# 面 ID、来源 kind、作用域、两维敏感度、单元 origin 任何一处漂移，都会导致
# 「目录装载失败」「页面少一个面」「能力裁剪错」这类静默问题。
#
# 用法（各仓并排检出时）：
#   scripts/check-collection-surfaces.sh [x-topology 根目录]
#   # 默认：wist-design 的上一级（wist-design 与 wist/ 平级）
#
# 退出码：0 = 全部一致；1 = 有不一致；2 = 环境不完整（缺文件 / 缺 python tomllib）。
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
REPO=${1:-"$ROOT/.."}

PY=""
if command -v python3.12 >/dev/null 2>&1; then
  PY=python3.12
elif command -v python3 >/dev/null 2>&1 && python3 -c 'import tomllib' >/dev/null 2>&1; then
  PY=python3
fi
if [ -z "$PY" ]; then
  printf 'ENV   找不到带 tomllib 的 python（需要 Python >= 3.11）\n'
  exit 2
fi

"$PY" - "$ROOT" "$REPO" <<'PY'
from __future__ import annotations

import re
import sys
from pathlib import Path

import tomllib

DESIGN = Path(sys.argv[1]).resolve()
REPO = Path(sys.argv[2]).resolve()

MODEL_FAMILIES = DESIGN / "jumo/model/static/control/module/agent/content/families.mju"
MODEL_ITEMS = DESIGN / "jumo/model/static/control/module/agent/content/items.mju"
CATALOG = REPO / "wist/wist-knowledge/catalog.toml"
PACKS = REPO / "wist/wist-knowledge/packs.toml"
TEMPLATES = REPO / "wist/wist-knowledge/templates.toml"
CONTRACTS = REPO / "wist/wist-contracts/src/work.rs"
WEB_GROUPS = REPO / "wist/wist-gateway-web/src/components/collectionFamilyGroups.ts"
WEB_WORK = REPO / "wist/wist-gateway-web/src/components/SubsystemAgentWorkView.tsx"
SOFTWARE_KB = REPO / "wist/wist-software-kb"

CONTENT_KINDS = {"Logs", "Metrics", "FlowRecords"}
SCOPES = {"host", "container", "service_instance"}
IMPACT_SCOPES = {"shared", "organization", "individual"}
EXPLOITABILITIES = {"unusable", "high_cost", "low_cost"}
PLATFORMS = {"linux", "macos", "windows"}
UNIT_ORIGINS = {"curated", "host_config"}
CAPABILITIES = {"collect_logs", "collect_metrics", "collect_flows"}
CAPABILITY_BY_CONTENT_KIND = {
    "Logs": "collect_logs",
    "Metrics": "collect_metrics",
    "FlowRecords": "collect_flows",
}
SOURCE_CONTENT_KIND = {
    "FileGlob": "Logs",
    "Exporter": "Logs",
    "UnifiedLogPredicate": "Logs",
    "MetricInterval": "Metrics",
    "KafkaCluster": "Metrics",
    "MysqlInstance": "Metrics",
    "PostgresInstance": "Metrics",
    "DorisCluster": "Metrics",
    "KeyProcessMetrics": "Metrics",
    "ContainerMetrics": "Metrics",
    "HostFlow": "FlowRecords",
    "InterfaceFlow": "FlowRecords",
    "WatchFlow": "FlowRecords",
}

fail = 0


def pass_(msg: str) -> None:
    print(f"PASS  {msg}")


def warn(msg: str) -> None:
    print(f"WARN  {msg}")


def bad(msg: str) -> None:
    global fail
    fail = 1
    print(f"FAIL  {msg}")


def need(path: Path, env_exit: bool = False) -> bool:
    if not path.exists():
        print(f"ENV   文件不存在: {path}")
        if env_exit:
            sys.exit(2)
        return False
    return True


for p in (MODEL_FAMILIES, MODEL_ITEMS, CATALOG, CONTRACTS):
    need(p, env_exit=True)

def parse_variant(text: str, name: str) -> set[str]:
    """取 `variant Name { ... }` 的取值，跳过 meta 块与注释。"""
    m = re.search(rf"variant\s+{re.escape(name)}\s*\{{(.*?)\n\}}", text, re.S)
    if not m:
        return set()
    body = m.group(1)
    out: set[str] = set()
    in_meta = 0
    for raw in body.splitlines():
        line = raw.split("//", 1)[0].strip()
        if not line:
            continue
        if in_meta:
            in_meta += line.count("{") - line.count("}")
            continue
        if re.match(r"^meta\s*\{", line):
            in_meta = max(0, line.count("{") - line.count("}"))
            continue
        for tok in line.split():
            if re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*", tok):
                out.add(tok)
    return out


def read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def parse_contract_module(text: str, module: str) -> set[str]:
    """取 `pub mod <module> { ... }` 里的字符串常量值。"""
    match = re.search(rf"pub mod {re.escape(module)}\s*\{{(.*?)\n\}}", text, re.S)
    if not match:
        return set()
    return set(re.findall(r'pub const [A-Z0-9_]+: &str = "([a-z_]+)";', match.group(1)))


def camel_to_snake(name: str) -> str:
    return re.sub(r"(?<!^)(?=[A-Z])", "_", name).lower()


# ── 1. 模型 ↔ 知识库：面闭集 ────────────────────────────────────────────────
model_families = parse_variant(read_text(MODEL_FAMILIES), "CollectionFamily")
try:
    catalog_doc = tomllib.loads(read_text(CATALOG))
except Exception as exc:  # noqa: BLE001
    print(f"ENV   catalog.toml 解析失败: {exc}")
    sys.exit(2)
families = catalog_doc.get("families", [])
units = catalog_doc.get("units", [])
catalog_families = {f.get("id") for f in families}

if not model_families or not catalog_families:
    bad("没能从模型或 catalog 解析出面闭集")
else:
    if model_families == catalog_families:
        pass_(f"模型 ↔ 知识库面闭集一致（{len(model_families)} 个面）")
    else:
        bad("模型 families.mju ↔ catalog.toml [[families]] 不一致")
        print("      仅模型:", sorted(model_families - catalog_families))
        print("      仅知识库:", sorted(catalog_families - model_families))

# ── 2. 模型 ↔ contracts：来源 kind 闭集 ─────────────────────────────────────
model_sources = parse_variant(read_text(MODEL_ITEMS), "CollectionSourceKind")
rust_text = read_text(CONTRACTS)
m = re.search(r"impl CollectionSourceKind \{(.*?)\n\}", rust_text, re.S)
contract_sources: set[str] = set()
if m:
    all_block = re.search(r"pub const ALL:\s*\[Self;\s*\d+\]\s*=\s*\[(.*?)\];", m.group(1), re.S)
    if all_block:
        contract_sources = set(re.findall(r"Self::([A-Za-z0-9_]+)", all_block.group(1)))
if not model_sources or not contract_sources:
    bad("没能从模型或 wist-contracts 解析出 CollectionSourceKind 闭集")
elif model_sources == contract_sources:
    pass_(f"模型 ↔ contracts 来源 kind 一致（{len(model_sources)} 种）")
else:
    bad("模型 CollectionSourceKind ↔ wist-contracts 不一致")
    print("      仅模型:", sorted(model_sources - contract_sources))
    print("      仅 contracts:", sorted(contract_sources - model_sources))

for model_variant, module_name in (
    ("CollectionExecutionShape", "execution_shape"),
    ("CollectionTargetMode", "target_mode"),
):
    model_values = {camel_to_snake(value) for value in parse_variant(read_text(MODEL_ITEMS), model_variant)}
    module_match = re.search(rf"pub mod {module_name}\s*\{{(.*?)\n\}}", rust_text, re.S)
    contract_values = (
        set(re.findall(r'pub const [A-Z0-9_]+: &str = "([a-z_]+)";', module_match.group(1)))
        if module_match
        else set()
    )
    if not model_values or not contract_values:
        bad(f"没能从模型或 contracts 解析出 {model_variant} 闭集")
    elif model_values == contract_values:
        pass_(f"模型 ↔ contracts {model_variant} 一致（{len(model_values)} 种）")
    else:
        bad(f"模型 {model_variant} ↔ contracts {module_name} 不一致")
        print("      仅模型:", sorted(model_values - contract_values))
        print("      仅 contracts:", sorted(contract_values - model_values))

# ── 3. 知识库面的类别级字段与闭集 ──────────────────────────────────────────
label_errors = []
for f in families:
    fid = f.get("id", "?")
    for field, allowed in (
        ("content_kind", CONTENT_KINDS),
        ("scope", SCOPES),
        ("impact_scope", IMPACT_SCOPES),
        ("exploitability", EXPLOITABILITIES),
    ):
        value = f.get(field)
        if value not in allowed:
            label_errors.append(f"面 {fid}: {field}={value!r} 不在闭集 {sorted(allowed)}")
    if not isinstance(f.get("semantics_version"), int):
        label_errors.append(f"面 {fid}: 缺 semantics_version")
    for p in f.get("platforms", []):
        if p not in PLATFORMS:
            label_errors.append(f"面 {fid}: 平台 {p!r} 不在闭集")
    for field in ("name_zh", "name_en", "summary_zh", "summary_en"):
        if not str(f.get(field, "")).strip():
            label_errors.append(f"面 {fid}: {field} 为空")
if label_errors:
    bad(f"catalog.toml 面字段/闭集有 {len(label_errors)} 处问题")
    for e in label_errors[:20]:
        print("      " + e)
else:
    pass_(f"catalog.toml 面字段与闭集完整（{len(families)} 个面）")

# ── 4. 知识库单元：引用、origin、平台、来源 kind、轴 A 派生 ────────────────
unit_errors = []
seen_units: set[str] = set()
family_content_kind = {f.get("id"): f.get("content_kind") for f in families}
for u in units:
    uid = u.get("unit_id", "?")
    if uid in seen_units:
        unit_errors.append(f"unit_id 重复: {uid}")
    seen_units.add(uid)
    fam = u.get("family")
    if fam not in catalog_families:
        unit_errors.append(f"{uid}: family {fam!r} 不在面闭集")
    if u.get("platform") not in PLATFORMS:
        unit_errors.append(f"{uid}: platform {u.get('platform')!r} 不在闭集")
    if u.get("origin") not in UNIT_ORIGINS:
        unit_errors.append(f"{uid}: origin={u.get('origin')!r} 不在闭集 {sorted(UNIT_ORIGINS)}")
    if u.get("capability") not in CAPABILITIES:
        unit_errors.append(f"{uid}: capability={u.get('capability')!r} 不在闭集")
    content_kind = family_content_kind.get(fam)
    expected_capability = CAPABILITY_BY_CONTENT_KIND.get(content_kind)
    if expected_capability and u.get("capability") != expected_capability:
        unit_errors.append(
            f"{uid}: capability={u.get('capability')!r} 与面 {fam} content_kind={content_kind!r} "
            f"派生的 {expected_capability!r} 不一致"
        )
    for src in u.get("sources", []):
        kind = src.get("kind")
        if kind not in contract_sources:
            unit_errors.append(f"{uid}: 来源 kind {kind!r} 不在 contracts 闭集")
        elif content_kind and SOURCE_CONTENT_KIND.get(kind) != content_kind:
            unit_errors.append(
                f"{uid}: 来源 kind {kind!r} 属于 {SOURCE_CONTENT_KIND.get(kind)!r}，"
                f"与面 {fam} content_kind={content_kind!r} 不一致"
            )
if unit_errors:
    bad(f"catalog.toml 单元有 {len(unit_errors)} 处问题")
    for e in unit_errors[:20]:
        print("      " + e)
else:
    pass_(f"catalog.toml 单元引用/origin/来源 kind/轴 A 派生一致（{len(units)} 个单元）")

# ── 5. 包 / 模板引用 ───────────────────────────────────────────────────────
for path, section, keys in (
    (PACKS, "pack", ("pack_id", "families", "unit_refs")),
    (TEMPLATES, "template", ("template_id",)),
):
    if not need(path):
        continue
    try:
        doc = tomllib.loads(read_text(path))
    except Exception as exc:  # noqa: BLE001
        bad(f"{path.name} 解析失败: {exc}")
        continue
    rows = doc.get(section, [])
    errs = []
    for row in rows:
        rid = row.get(keys[0], "?")
        for fam in row.get("families", []):
            if fam not in catalog_families:
                errs.append(f"{rid}: family {fam!r} 不在面闭集")
        for ref in row.get("unit_refs", []):
            if ref not in seen_units:
                errs.append(f"{rid}: unit_ref {ref!r} 不存在")
    if errs:
        bad(f"{path.name} 引用有 {len(errs)} 处问题")
        for e in errs[:10]:
            print("      " + e)
    else:
        pass_(f"{path.name} 引用一致（{len(rows)} 条）")

# ── 6. web 展示分组与作用域常量（过渡期必须覆盖且一致）─────────────────────
if need(WEB_GROUPS, env_exit=False):
    text = read_text(WEB_GROUPS)
    m = re.search(r"export const FAMILY_GROUPS[^=]*=\s*\[(.*?)\n\];", text, re.S)
    web_families: set[str] = set()
    if m:
        for fam_block in re.findall(r"families:\s*\[(.*?)\]", m.group(1), re.S):
            web_families.update(re.findall(r'"([A-Za-z0-9_]+)"', fam_block))
    if web_families == catalog_families:
        pass_(f"web FAMILY_GROUPS 覆盖全部面（{len(web_families)} 个）")
    else:
        bad("web FAMILY_GROUPS 与知识库面闭集不一致")
        print("      web 缺少:", sorted(catalog_families - web_families))
        print("      web 多出:", sorted(web_families - catalog_families))
else:
    print(f"SKIP 找不到 web 分组（{WEB_GROUPS}）")

if need(WEB_GROUPS, env_exit=False) and need(WEB_WORK, env_exit=False):
    groups_text = read_text(WEB_GROUPS)
    work_text = read_text(WEB_WORK)
    if (
        "scope === \"service_instance\"" in groups_text
        and "SERVICE_FAMILIES" not in groups_text
        and "familyScope(" in work_text
    ):
        pass_("web 按 catalog scope 分流（无手写作用域常量）")
    else:
        bad("web 作用域分流失效：应从 catalog 的 scope 派生 familyScope")
else:
    print(f"SKIP 找不到 web 作用域分流文件（{WEB_GROUPS} / {WEB_WORK}）")

# ── 7. software-kb profiles 引用的面必须在词表内 ──────────────────────────
if SOFTWARE_KB.exists():
    errs = []
    count = 0
    for prof in sorted((SOFTWARE_KB / "profiles").glob("*/*.toml")):
        try:
            doc = tomllib.loads(read_text(prof))
        except Exception as exc:  # noqa: BLE001
            errs.append(f"{prof.relative_to(SOFTWARE_KB)}: TOML 解析失败: {exc}")
            continue
        obs = doc.get("observability", {})
        for field in ("log_faces", "metric_faces"):
            for fam in obs.get(field, []):
                if fam not in catalog_families:
                    errs.append(f"{prof.relative_to(SOFTWARE_KB)}: {field} {fam!r} 不在面闭集")
        count += 1
    if errs:
        bad(f"wist-software-kb profiles 有 {len(errs)} 处问题")
        for e in errs[:15]:
            print("      " + e)
    else:
        pass_(f"wist-software-kb profiles 面引用一致（{count} 个 profile）")
else:
    print(f"SKIP 找不到 software-kb（{SOFTWARE_KB}）")

# ── 8. 敏感度策略表（D9）：3×3 / 参数 / 规则组 / catalog_version ──────
POLICY = REPO / "wist/wist-knowledge/sensitivity-policy.toml"
if need(POLICY, env_exit=False):
    try:
        policy = tomllib.loads(read_text(POLICY))
    except Exception as exc:  # noqa: BLE001
        bad(f"sensitivity-policy.toml 解析失败: {exc}")
        policy = None
    if policy is not None:
        TIERS = ["open", "internal", "restricted", "strict"]
        EXPECTED = {
            ("shared", "unusable"): "open",
            ("shared", "high_cost"): "internal",
            ("shared", "low_cost"): "restricted",
            ("organization", "unusable"): "internal",
            ("organization", "high_cost"): "restricted",
            ("organization", "low_cost"): "strict",
            ("individual", "unusable"): "restricted",
            ("individual", "high_cost"): "strict",
            ("individual", "low_cost"): "strict",
        }
        REDACTION = {"none", "secrets_basic", "secrets_strict", "identity_hash"}
        errs = []
        severity = policy.get("severity", {})
        for (impact, exploit), expected in EXPECTED.items():
            actual = severity.get(impact, {}).get(exploit)
            if actual != expected:
                errs.append(f"severity {impact}/{exploit} = {actual!r}（期望 {expected!r}）")
        params = policy.get("params", {})
        for tier in TIERS:
            row = params.get(tier)
            if not isinstance(row, dict):
                errs.append(f"params.{tier} 缺失")
                continue
            for field in ("retention_days_logs", "retention_days_metrics", "retention_days_flow_records"):
                if not isinstance(row.get(field), int) or row[field] <= 0:
                    errs.append(f"params.{tier}.{field} 必须为正整数")
            for group in row.get("redaction_groups", []):
                if group not in REDACTION:
                    errs.append(f"params.{tier}.redaction_groups 含未知规则组 {group!r}")
            if not row.get("read_roles"):
                errs.append(f"params.{tier}.read_roles 不能为空")
            if not row.get("allowed_sinks"):
                errs.append(f"params.{tier}.allowed_sinks 不能为空")
        legacy = policy.get("legacy_6", {})
        for key in ("metrics", "paths", "commandlines", "identities", "secret_metadata", "security_posture"):
            row = legacy.get(key, {})
            if not row.get("impact_scope") or not row.get("exploitability"):
                errs.append(f"legacy_6.{key} 缺两维取值")
        if policy.get("catalog_version") != catalog_doc.get("catalog_version"):
            errs.append(
                f"catalog_version={policy.get('catalog_version')!r} 与 catalog.toml "
                f"{catalog_doc.get('catalog_version')!r} 不一致"
            )
        if errs:
            bad(f"sensitivity-policy.toml 有 {len(errs)} 处问题")
            for e in errs[:20]:
                print("      " + e)
        else:
            pass_("sensitivity-policy.toml 3×3/参数/规则组/版本一致")
else:
    print(f"SKIP 找不到敏感度策略表（{POLICY}）")

# ── 9. 服务类型→面投影（D4）与 software-kb profile 一致 ────────────
SERVICE_FACES = REPO / "wist/wist-knowledge/service-faces.toml"
if need(SERVICE_FACES, env_exit=False) and SOFTWARE_KB.exists():
    try:
        faces_doc = tomllib.loads(read_text(SERVICE_FACES))
    except Exception as exc:  # noqa: BLE001
        bad(f"service-faces.toml 解析失败: {exc}")
        faces_doc = None
    if faces_doc is not None:
        products = []
        for prod in sorted((SOFTWARE_KB / "products").glob("*.toml")):
            doc = tomllib.loads(read_text(prod))
            names = {str(doc.get("canonical_name", "")).lower()}
            names.update(str(a).lower() for a in doc.get("aliases", []))
            products.append((names, doc))
        errs = []
        if faces_doc.get("catalog_version") != catalog_doc.get("catalog_version"):
            errs.append(
                f"catalog_version={faces_doc.get('catalog_version')!r} 与 catalog.toml "
                f"{catalog_doc.get('catalog_version')!r} 不一致"
            )
        for service_type, spec in faces_doc.get("service_types", {}).items():
            for field in ("log_faces", "metric_faces"):
                for fam in spec.get(field, []):
                    if fam not in catalog_families:
                        errs.append(f"service_types.{service_type}.{field} {fam!r} 不在面闭集")
            matched = next((doc for names, doc in products if service_type.lower() in names), None)
            if matched is None:
                if spec.get("log_faces") or spec.get("metric_faces"):
                    errs.append(f"service_types.{service_type} 有面但找不到对应 product")
                continue
            profile = SOFTWARE_KB / "profiles" / matched.get("canonical_name", "") / "default.toml"
            if not profile.exists():
                errs.append(f"service_types.{service_type}: 缺 profile {profile.relative_to(SOFTWARE_KB)}")
                continue
            obs = tomllib.loads(read_text(profile)).get("observability", {})
            for field in ("log_faces", "metric_faces"):
                expected = sorted(obs.get(field, []))
                actual = sorted(spec.get(field, []))
                if actual != expected:
                    errs.append(f"service_types.{service_type}.{field}={actual} 与 profile {expected} 不一致")
        if errs:
            bad(f"service-faces.toml 与 software-kb profile 有 {len(errs)} 处不一致")
            for e in errs[:15]:
                print("      " + e)
        else:
            pass_(f"service-faces.toml ↔ software-kb profile 一致（{len(faces_doc.get('service_types', {}))} 种服务类型）")
else:
    print(f"SKIP 找不到服务类型投影或 software-kb（{SERVICE_FACES}）")

# ── 10. 结果/原因词表与消费方接线（D10）──────────────────────────────
LOCAL_WORK = REPO / "wist/wist-contracts/src/local_work.rs"
VALIDATE_COLLECTION = REPO / "wist/wist-validate/src/collection.rs"
GATEWAY_AGENT_OPS = REPO / "wist/wist-gateway/src/api/agent_ops.rs"
AGENTD_COLLECTION_HEALTH = REPO / "wist/wist-agentd/src/runtime/collection_health.rs"
if need(LOCAL_WORK, env_exit=False):
    local_work = read_text(LOCAL_WORK)
    REQUIRED_CLOSED_SETS = {
        "collection_prerequisites": {"ready", "blocked"},
        "collection_result": {"success", "partial", "failure", "cancelled", "pending"},
        "collection_target_status": {"succeeded", "failed", "pending"},
        "collection_status": {"ok", "degraded", "failed", "unknown", "paused"},
        "collection_reason_kind": {
            "collect_not_ready",
            "agent_too_old",
            "match_unsatisfied",
            "fact_not_collected",
            "unreadable",
            "source_not_resolved",
        },
    }
    errs = []
    for module_name, required in REQUIRED_CLOSED_SETS.items():
        values = parse_contract_module(local_work, module_name)
        missing = sorted(required - values)
        if not values:
            errs.append(f"local_work.rs: 没解析到 {module_name} 闭集")
        elif missing:
            errs.append(f"{module_name}: 缺少 {missing}")
    if errs:
        bad(f"wist-contracts 结果/原因闭集有问题（{len(errs)} 处）")
        for e in errs[:15]:
            print("      " + e)
    else:
        pass_("wist-contracts 结果/原因闭集齐全（prerequisites/result/status/target/reason）")

    consumers = [
        (
            "wist-validate",
            VALIDATE_COLLECTION,
            [
                "validate_agent_status_report",
                "collection_prerequisites::is_valid",
                "collection_result::is_valid",
                "collection_target_status::is_valid",
                "collection_reason_kind::is_valid",
            ],
        ),
        (
            "wist-gateway",
            GATEWAY_AGENT_OPS,
            ["wist_validate::collection::validate_agent_status_report"],
        ),
        (
            "wist-agentd",
            AGENTD_COLLECTION_HEALTH,
            [
                "collection_prerequisites",
                "collection_result",
                "collection_reason_kind",
                "collection_status",
            ],
        ),
    ]
    for label, path, markers in consumers:
        if not path.exists():
            print(f"SKIP 找不到 {label}（{path}）")
            continue
        text = read_text(path)
        missing = [marker for marker in markers if marker not in text]
        if missing:
            bad(f"{label} 未接线到 canonical 结果词表：缺 {missing}")
        else:
            pass_(f"{label} 使用 canonical 结果词表")

sys.exit(fail)
PY
exit $?
