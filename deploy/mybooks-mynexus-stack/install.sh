#!/usr/bin/env bash
# ============================================================================
# MyBooks + MyNexus 二合一【统一安装器】
#
# 自动识别两种场景，无需你判断：
#   · 全新安装：NAS 上没有旧 mybooks 容器、没有旧 audiobook 目录
#               → 自动建好数据目录骨架，直接起栈
#   · 老用户迁移：检测到旧容器 / 旧 audiobook 目录
#               → 自动探测真实书库、停旧栈、旧目录改名 .old，再起新栈
#
# 已内置兜住的问题（不用你操心）：
#   - MyNexus 数据/配置目录固定在 deploy-stack 之外，升级改名为 .old 不丢 AI 解析数据，
#     且会把旧 deploy-stack(.old)/mynexus-data|config 里的数据自动迁过来
#   - bind mount 目录（mynexus-data/config、DATA_DIR/books 骨架）自动预建 + 授权
#   - 本机 Docker 没有该镜像就自动从旁边的离线包 docker load，不让你去 pull（绕开群晖 TLS 证书坑）
#   - DATA_DIR 自动探测 + 体检，填错会明确警告
#   - 起完容器做健康检查，没起来直接给排查命令
#   - 升级重装免重输 key：解压新包前把旧 deploy-stack 改名为 deploy-stack.old，
#     本脚本会自动从 deploy-stack.old/.env 继承已填好的 key/token（只继承到仍是
#     占位符的字段，绝不覆盖你新填的真值）。全新安装没有旧目录时照常提示输入。
#
# 用法：
#   ./install.sh                # 逐步确认（推荐）
#   ./install.sh --yes          # 跳过确认，全自动
#   ./install.sh --dry-run      # 只打印计划，不实际执行
#   OLD_DIR=/path/audiobook ./install.sh   # 手动指定旧目录（书库目录探测用）
#   OLD_STACK_DIR=/path/deploy-stack.old ./install.sh  # 手动指定旧配置目录（key 继承用）
#
# 前置：全新安装时 .env 里填好 LLM_API_KEY / AI_API_KEY（你的 OpenRouter key，私人凭证无法代填）；
#       升级安装时把旧目录留成 deploy-stack.old，key 会自动继承，无需重填。
#       两个离线镜像包（mybooks full + mynexus）会按需自动 load。
# ============================================================================
set -euo pipefail

# ---------- 可配置项 ----------
OLD_CONTAINER="${OLD_CONTAINER:-mybooks}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OLD_DIR="${OLD_DIR:-$SCRIPT_DIR/../audiobook}"
BACKUP_SUFFIX="${BACKUP_SUFFIX:-.old}"
COMPOSE_FILE="$SCRIPT_DIR/docker-compose.yml"
ENV_FILE="$SCRIPT_DIR/.env"

# ---------- 参数 ----------
YES=0; DRY=0
for arg in "$@"; do
  case "$arg" in
    --yes) YES=1 ;;
    --dry-run) DRY=1 ;;
    -h|--help) sed -n '2,32p' "$0"; exit 0 ;;
    *) echo "[!] 未知参数: $arg（可用 --yes / --dry-run / --help）"; exit 1 ;;
  esac
done

# ---------- 日志 / 执行封装 ----------
log()  { printf '%s\n' "$*"; }
ok()   { printf '  [OK] %s\n' "$*"; }
warn() { printf '  [!] %s\n' "$*"; }
err()  { printf '  [X] %s\n' "$*"; }
step() { printf '\n==> %s\n' "$*"; }
run() {
  if [ "$DRY" = 1 ]; then printf '  [DRY-RUN] '; printf '%q ' "$@"; printf '\n'
  else "$@"; fi
}
confirm() {
  [ "$YES" = 1 ] && return 0
  [ "$DRY" = 1 ] && return 0
  printf '\n>>> %s [y/N] ' "$1"; read -r ans
  case "$ans" in y|Y|yes|YES) return 0 ;; *) log "已取消。"; exit 0 ;; esac
}
die() { err "$1"; shift; [ $# -gt 0 ] && printf '%s\n' "$@"; exit 1; }

# 从 .env 读某个 key（去引号/去 \r）
env_get() {
  grep -E "^[[:space:]]*$1=" "$ENV_FILE" | head -1 \
    | sed "s/^[^=]*=//; s/^[\"']//; s/[\"']$//" | tr -d '\r'
}

# 从【指定】env 文件读 key（用于旧目录 deploy-stack.old/.env）
# 用法: env_get_file <文件> <key>
env_get_file() {
  local f="$1" k="$2"
  [ -f "$f" ] || return 0
  grep -E "^[[:space:]]*$k=" "$f" | head -1 \
    | sed "s/^[^=]*=//; s/^[\"']//; s/[\"']$//" | tr -d '\r'
}

# 写回 .env 的某个 key（存在则整行替换，不存在则追加）
env_set() {
  local key="$1" val="$2"
  if grep -qE "^[[:space:]]*${key}=" "$ENV_FILE"; then
    sed -i.bak "s|^[[:space:]]*${key}=.*|${key}=${val}|" "$ENV_FILE" && rm -f "${ENV_FILE}.bak"
  else
    printf '\n%s=%s\n' "$key" "$val" >> "$ENV_FILE"
  fi
}

# 判断路径是否落在部署程序目录（deploy-stack / deploy-stack.old）内部。
# 这种路径会随升级改名被埋进 .old，绝不能作为 MyNexus 的数据/配置目录。
is_inside_program_dir() {
  local p="$1" old_abs
  old_abs="$(cd "$OLD_STACK_DIR" 2>/dev/null && pwd || printf '%s' "$OLD_STACK_DIR")"
  case "$p" in
    "$SCRIPT_DIR"|"$SCRIPT_DIR"/*|"$OLD_STACK_DIR"|"$OLD_STACK_DIR"/*|"$old_abs"|"$old_abs"/*) return 0 ;;
  esac
  return 1
}

# 解析 MyNexus 数据/配置目录：优先 .env 里显式的绝对路径（且不在程序目录内），
# 否则落到 DATA_DIR 下的固定子目录。DATA_DIR 已在上面校验为绝对路径且不在旧程序目录内，
# 因此这两个目录天然在 deploy-stack 之外，升级改名 .old 不会再丢数据，且自带备份覆盖。
resolve_mynx_dirs() {
  local dd dc
  dd="$(env_get MYNEXUS_DATA_DIR)"
  dc="$(env_get MYNEXUS_CONFIG_DIR)"
  case "$dd" in /*) ;; *) dd="" ;; esac
  case "$dc" in /*) ;; *) dc="" ;; esac
  if is_inside_program_dir "$dd"; then dd=""; fi
  if is_inside_program_dir "$dc"; then dc=""; fi
  [ -z "$dd" ] && dd="$DATA_DIR/mynexus-data"
  [ -z "$dc" ] && dc="$DATA_DIR/mynexus-config"
  MYNX_DATA_DIR="$dd"
  MYNX_CONFIG_DIR="$dc"
}

# 把旧部署里被改名埋住的数据迁到新目录（幂等；目标已非空则两边都留、不覆盖）。
migrate_mynx_dir() {
  local src="$1" dst="$2" label="$3"
  [ -d "$src" ] || return 0
  [ "$src" = "$dst" ] && return 0
  [ -z "$(ls -A "$src" 2>/dev/null)" ] && return 0
  if [ -d "$dst" ] && [ -n "$(ls -A "$dst" 2>/dev/null)" ]; then
    warn "$label 目标已有数据，跳过自动迁移（两边都保留、不覆盖）: $dst"
    return 0
  fi
  if [ "$DRY" = 1 ]; then
    printf '  [DRY-RUN] cp -a %s/. %s/\n' "$src" "$dst"
    return 0
  fi
  mkdir -p "$dst"
  cp -a "$src"/. "$dst"/ || die "$label 迁移失败: $src → $dst（请手动 cp -a 后重跑）"
  ok "$label 已从 $src 迁移到 $dst"
}

# 升级时复用旧配置：解压新包前若把旧 deploy-stack 改名为 deploy-stack.old，
# 这里从旧 .env 继承已填好的 key / token，避免每次重装都要重新输入。
# 只继承到「新 .env 当前仍是占位符」的字段，绝不覆盖已填好的真值。
OLD_STACK_DIR="${OLD_STACK_DIR:-$SCRIPT_DIR/../deploy-stack.old}"
OLD_STACK_ENV="$OLD_STACK_DIR/.env"

# ---------- 0. 前置检查 ----------
step "前置检查"
command -v docker >/dev/null 2>&1 || die "找不到 docker 命令，请在能运行 docker 的用户下执行。"
[ -f "$COMPOSE_FILE" ] || die "找不到 $COMPOSE_FILE"
[ -f "$ENV_FILE" ]    || die "找不到 $ENV_FILE"
ok "docker 可用，compose 与 .env 就位"

# ---------- 工具：书库判定 ----------
looks_like_library() {
  local d="$1"
  [ -d "$d/books/settings" ] && return 0
  [ -d "$d/books/library" ] && return 0
  [ -f "$d/books/search_index.db" ] && return 0
  return 1
}
count_books() {
  local lib="$1/books/library"
  [ -d "$lib" ] && find "$lib" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' ' || printf '0'
}

# ============ 1. 自动判定场景 ============
step "1/7 判定安装场景"
HAS_OLD_CONTAINER=0
HAS_OLD_DIR=0
docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$OLD_CONTAINER" && HAS_OLD_CONTAINER=1
[ -d "$OLD_DIR" ] && HAS_OLD_DIR=1

if [ "$HAS_OLD_CONTAINER" = 1 ] || [ "$HAS_OLD_DIR" = 1 ]; then
  MODE="migrate"; log "  检测到旧部署 → 场景：老用户迁移"
  [ "$HAS_OLD_CONTAINER" = 1 ] && log "    · 旧容器 $OLD_CONTAINER 存在"
  [ "$HAS_OLD_DIR" = 1 ] && log "    · 旧目录 $OLD_DIR 存在"
else
  MODE="fresh"; log "  未检测到旧部署 → 场景：全新安装"
fi

# ============ 2. 确定 DATA_DIR ============
step "2/7 确定数据目录 DATA_DIR"
DATA_DIR=""
ENV_DEFAULT="$(env_get DATA_DIR)"

# 探测顺序：旧容器挂载 → 旧目录 .env → 扫同级候选书库
if [ "$HAS_OLD_CONTAINER" = 1 ]; then
  CAND="$(docker inspect "$OLD_CONTAINER" \
    --format '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Source}}{{end}}{{end}}' 2>/dev/null || true)"
  [ -n "$CAND" ] && DATA_DIR="$CAND" && ok "从旧容器探测到: $DATA_DIR"
fi
if [ -z "$DATA_DIR" ] && [ -f "$OLD_DIR/.env" ]; then
  CAND="$(grep -E '^[[:space:]]*DATA_DIR=' "$OLD_DIR/.env" | head -1 \
    | sed 's/^[^=]*=//; s/^["'"'"']//; s/["'"'"']$//' | tr -d '\r')"
  [ -n "$CAND" ] && DATA_DIR="$CAND" && ok "从旧 .env 读到: $DATA_DIR"
fi
if [ -z "$DATA_DIR" ] && [ "$MODE" = migrate ]; then
  PARENT="$(dirname "$OLD_DIR")"
  for d in "$PARENT"/*; do
    [ -d "$d" ] || continue
    if looks_like_library "$d"; then
      log "    候选书库: $d  (书数: $(count_books "$d"))"
      [ -z "$DATA_DIR" ] && DATA_DIR="$d"
    fi
  done
  [ -n "$DATA_DIR" ] && ok "扫描候选选中: $DATA_DIR"
fi

# 没探测到：全新安装用 .env 预填值；迁移则让用户确认
if [ -z "$DATA_DIR" ]; then
  if [ "$MODE" = fresh ]; then
    DATA_DIR="$ENV_DEFAULT"
    ok "全新安装，采用 .env 预填值: $DATA_DIR"
  else
    warn "迁移模式下没能探测到书库，请手动输入书库绝对路径。"
    printf '  书库路径（直接回车用 .env 值 [%s]）: ' "$ENV_DEFAULT"
    read -r DATA_DIR
    [ -z "$DATA_DIR" ] && DATA_DIR="$ENV_DEFAULT"
  fi
fi

# 绝对路径校验
case "$DATA_DIR" in
  /*) ;;
  *) die "DATA_DIR 必须是绝对路径，收到: [$DATA_DIR]。请在 .env 里改成 / volume1/... 这种绝对路径。" ;;
esac

# 体检 / 自动建骨架
if [ -d "$DATA_DIR" ]; then
  if looks_like_library "$DATA_DIR"; then
    ok "书库体检通过: $DATA_DIR (书数: $(count_books "$DATA_DIR"))"
  elif [ "$MODE" = fresh ]; then
    ok "数据目录已存在（全新安装，稍后建书库骨架）: $DATA_DIR"
  else
    warn "⚠ $DATA_DIR 看起来不像书库（无 books/settings 或 books/library）。"
    confirm "确认用这个路径吗？填错会导致书库为空。"
  fi
else
  if [ "$MODE" = fresh ]; then
    ok "数据目录不存在，稍后自动创建: $DATA_DIR"
  else
    warn "⚠ 迁移模式但数据目录不存在: $DATA_DIR（将创建空书库，原有书不会自动出现）"
    confirm "确认继续吗？"
  fi
fi

# 若数据目录恰好在旧程序目录内，改名后路径要跟着改
if [ "$MODE" = migrate ] && [ -d "$OLD_DIR" ]; then
  OLD_ABS="$(cd "$OLD_DIR" 2>/dev/null && pwd)"
  case "$DATA_DIR" in
    "$OLD_ABS"/*)
      NEW_DATA="${OLD_ABS}${BACKUP_SUFFIX}${DATA_DIR#$OLD_ABS}"
      warn "数据目录在旧程序目录内，改名后变为: $NEW_DATA"
      DATA_DIR="$NEW_DATA" ;;
  esac
fi
ok "最终 DATA_DIR = $DATA_DIR"

# ============ 3. 配置检查 / 生成 ============
step "3/7 检查 LLM Key 与 API Token"

# 占位符判定：空 / 含中文等非 ASCII / 常见占位字样。
# 关键：随包 .env 的默认是「sk-or-v1-你的OpenRouter密钥」，含中文。HTTP 请求头
# 只允许 ASCII，这种占位符一旦被写进设置页，AI 助手/AI 刮削调用时 openai SDK
# 会直接抛 'ascii' codec can't encode characters 而崩溃。必须在这里拦住。
is_placeholder_key() {
  local v="$1"
  [ -z "$v" ] && return 0
  # 非 ASCII（中文全角等）——真实 API key 一定是纯 ASCII
  if printf '%s' "$v" | LC_ALL=C grep -q '[^ -~]'; then return 0; fi
  # 常见占位字样
  if printf '%s' "$v" | grep -qiE '在这里填|你的|your[_-]*(api[_-]*)?key|your[_-]*token|placeholder|please[_-]?change|replace[_-]?me|xxxx+|示例|example|<[^>]+>'; then return 0; fi
  return 1
}

# 旧包 .env 曾把地址/模型写死为 OpenRouter 默认。重装时若旧值仍是这些
# 默认值（用户没手动改过），不要带回，否则会把新模板的 DeepSeek 默认覆盖回去，
# 又出现「一重装就变回 openrouter」。用户真正改过的值照常带回。
is_legacy_default() {
  local key="$1" v="$2"
  case "$key" in
    AI_BASE_URL|LLM_BASE_URL)
      [ "$v" = "https://openrouter.ai/api/v1" ] && return 0 ;;
    AI_MODEL|LLM_MODEL)
      [ "$v" = "openrouter/free" ] && return 0 ;;
  esac
  return 1
}

# 交互式询问并写回 .env 的某个 key
ask_key() {
  local key="$1" label="$2" current="$3" newval=""
  if [ "$YES" = 1 ] || [ "$DRY" = 1 ]; then
    warn "$label 仍是占位符，但当前是 --yes/--dry-run 模式无法交互。"
    return 1
  fi
  printf '\n>>> %s 还是占位符，会损坏 AI 功能。请输入真实 key（留空跳过）: ' "$label"
  read -r newval
  if [ -z "$newval" ]; then
    warn "$label 未修改；AI 功能不可用，稍后可编辑 .env 重试。"
    return 1
  fi
  if is_placeholder_key "$newval"; then
    err "$label 仍是占位符/含中文，已忽略。"
    return 1
  fi
  if [ "$DRY" = 0 ]; then
    sed -i.bak "s|^[[:space:]]*${key}=.*|${key}=${newval}|" "$ENV_FILE" && rm -f "${ENV_FILE}.bak"
  fi
  ok "$label 已写入 .env"
  return 0
}

# 从旧配置继承单个字段：仅当新值是占位符、旧值有效时才继承，
# 绝不覆盖新 .env 里已经填好的真值。返回 1 表示"无需继承/无值可继承"。
inherit_from_old() {
  local key="$1" label="$2" oldval newval
  oldval="$(env_get_file "$OLD_STACK_ENV" "$key")"
  newval="$(env_get "$key")"
  if ! is_placeholder_key "$newval"; then
    ok "$label 已是有效值，跳过继承"
    return 0
  fi
  if is_placeholder_key "$oldval"; then
    return 1
  fi
  if [ "$DRY" = 1 ]; then
    printf '  [DRY-RUN] 从旧 .env 继承 %s=%s\n' "$key" "$oldval"
    return 0
  fi
  sed -i.bak "s|^[[:space:]]*${key}=.*|${key}=${oldval}|" "$ENV_FILE" && rm -f "${ENV_FILE}.bak"
  ok "$label 已从 deploy-stack.old/.env 继承"
  return 0
}

# 从旧 .env 带回用户改过的 AI/LLM 配置项（URL / 模型 / provider 等）。
# 与上面的 inherit_from_old 不同：这些字段在新 .env 里本来就有合法的包默认值
# （openrouter），不算占位符，用「新值是占位符才继承」的规则会被跳过；
# 这里只要旧值有效、且和包默认值不同，就认定为「用户自己改过的」，带回新 .env，
# 避免每次 onekey 重装都退回 openrouter 默认——这正是「配置→重装→回默认」死循环的
# 另一半根因（另一半是 manual.py 无条件覆盖 auto.py，已在该文件修复）。
carry_config_from_old() {
  local key="$1" label="$2" oldval newval
  oldval="$(env_get_file "$OLD_STACK_ENV" "$key")"
  newval="$(env_get "$key")"
  if [ -z "$oldval" ] || is_placeholder_key "$oldval" || is_legacy_default "$key" "$oldval"; then
    return 1
  fi
  if [ "$oldval" = "$newval" ]; then
    return 0
  fi
  if [ "$DRY" = 1 ]; then
    printf '  [DRY-RUN] 从旧 .env 带回用户配置 %s=%s\n' "$key" "$oldval"
    return 0
  fi
  sed -i.bak "s|^[[:space:]]*${key}=.*|${key}=${oldval}|" "$ENV_FILE" && rm -f "${ENV_FILE}.bak"
  ok "$label 已从 deploy-stack.old/.env 带回 ($oldval)"
  return 0
}

if [ -f "$OLD_STACK_ENV" ]; then
  log ""
  ok "检测到旧配置: $OLD_STACK_ENV，尝试继承已填的 key/token（免得重新输入）"
  inherit_from_old LLM_API_KEY     "LLM_API_KEY"     || true
  inherit_from_old AI_API_KEY      "AI_API_KEY"      || true
  inherit_from_old MYNEXUS_API_TOKEN "MYNEXUS_API_TOKEN" || true
  log "  同时带回用户改过的 AI/LLM 地址与模型（不再退回包默认）"
  carry_config_from_old AI_BASE_URL   "AI_BASE_URL"   || true
  carry_config_from_old AI_MODEL      "AI_MODEL"      || true
  carry_config_from_old AI_MCP_TOKEN  "AI_MCP_TOKEN"  || true
  carry_config_from_old LLM_PROVIDER  "LLM_PROVIDER"  || true
  carry_config_from_old LLM_BASE_URL  "LLM_BASE_URL"  || true
  carry_config_from_old LLM_MODEL     "LLM_MODEL"     || true
  # 老部署若自定义过 MyNexus 数据/配置目录，也带回来（仍会在 resolve 里挡掉程序目录内的值）
  carry_config_from_old MYNEXUS_DATA_DIR   "MYNEXUS_DATA_DIR"   || true
  carry_config_from_old MYNEXUS_CONFIG_DIR "MYNEXUS_CONFIG_DIR" || true
else
  log "  未检测到 deploy-stack.old/.env（全新安装，或没留旧配置）"
fi

# ============ 确定 MyNexus 数据/配置目录（★必须在 deploy-stack 之外）============
# 这是「升级改名 .old 就丢 AI 解析数据」的根因修复：目录不跟着程序目录走。
resolve_mynx_dirs
ok "MyNexus 数据目录 = $MYNX_DATA_DIR"
ok "MyNexus 配置目录 = $MYNX_CONFIG_DIR"

LLM_KEY="$(env_get LLM_API_KEY)"
AI_KEY="$(env_get AI_API_KEY)"
if is_placeholder_key "$LLM_KEY"; then
  warn "LLM_API_KEY 还是占位符：MyBooks 正常用，但 MyNexus AI 不工作。"
  ask_key LLM_API_KEY "LLM_API_KEY" "$LLM_KEY" && LLM_KEY="$(env_get LLM_API_KEY)"
else
  ok "LLM_API_KEY 已填写"
fi
if is_placeholder_key "$AI_KEY"; then
  warn "AI_API_KEY 还是占位符：全局 AI 助手/AI 刮削会报 ascii 编码错误。"
  ask_key AI_API_KEY "AI_API_KEY" "$AI_KEY" && AI_KEY="$(env_get AI_API_KEY)"
else
  ok "AI_API_KEY 已填写（全局 AI 助手）"
fi
# 最终校验：只要仍是占位符就再强调一次（--yes 场景下不阻断，但给出醒目指引）
if is_placeholder_key "$AI_KEY"; then
  warn "提醒：请编辑 $ENV_FILE 把 AI_API_KEY / LLM_API_KEY 换成真实的 OpenRouter key（纯英文数字），再重新运行 install.sh。"
fi

TOKEN="$(env_get MYNEXUS_API_TOKEN)"
if printf '%s' "$TOKEN" | grep -q 'please-change-me\|^[[:space:]]*$'; then
  if command -v openssl >/dev/null 2>&1; then NEWTOKEN="$(openssl rand -hex 24)"
  else NEWTOKEN="mynx-$(date +%s)-$$-$(head -c6 /dev/urandom | od -An -tx1 | tr -d ' \n')"; fi
  ok "自动生成随机 token（长度 ${#NEWTOKEN}）"
  [ "$DRY" = 0 ] && sed -i.bak "s|^[[:space:]]*MYNEXUS_API_TOKEN=.*|MYNEXUS_API_TOKEN=$NEWTOKEN|" "$ENV_FILE" && rm -f "${ENV_FILE}.bak"
else
  ok "MYNEXUS_API_TOKEN 已配置"
fi
# 写回 DATA_DIR 与 MyNexus 外置目录（用 env_set：不存在就追加，兼容老 .env 没有这两个键）
if [ "$DRY" = 0 ]; then
  env_set DATA_DIR            "$DATA_DIR"
  env_set MYNEXUS_DATA_DIR    "$MYNX_DATA_DIR"
  env_set MYNEXUS_CONFIG_DIR  "$MYNX_CONFIG_DIR"
fi
ok "DATA_DIR / MYNEXUS_DATA_DIR / MYNEXUS_CONFIG_DIR 已写入 .env"

# ============ 4. 预建所有 bind mount 目录（关键：群晖不会自动建）============
step "4/7 预建挂载目录并授权"
PUID_VAL="$(env_get PUID)"; [ -z "$PUID_VAL" ] && PUID_VAL=1026
PGID_VAL="$(env_get PGID)"; [ -z "$PGID_VAL" ] && PGID_VAL=100

# 需要存在的目录：数据目录骨架 + MyNexus 两个【外置】挂载点（★不在 deploy-stack 内）
DIRS_TO_MAKE="$DATA_DIR/books/settings $DATA_DIR/books/library $MYNX_DATA_DIR $MYNX_CONFIG_DIR"
for d in $DIRS_TO_MAKE; do
  if [ ! -d "$d" ]; then run mkdir -p "$d"; ok "已创建 $d"
  else ok "已存在 $d"; fi
done
if [ "$DRY" != 1 ]; then
  for d in $DIRS_TO_MAKE; do
    chown -R "${PUID_VAL}:${PGID_VAL}" "$d" 2>/dev/null \
      || warn "授权失败（可手动 chown -R ${PUID_VAL}:${PGID_VAL} $d）"
  done
fi

# ============ 5. 镜像准备（本机 Docker 优先，缺失自动从离线包 load）============
step "5/7 检查镜像（本机 Docker 优先，缺失自动导入离线包）"
ensure_image() {
  local tag="$1"; shift
  local tars=("$@")
  if docker image inspect "$tag" >/dev/null 2>&1; then
    ok "本机 Docker 已有镜像: $tag"; return 0
  fi
  log "本机 Docker 无 $tag，查找离线包..."
  local found=""
  for t in "${tars[@]}"; do
    for cand in "$SCRIPT_DIR/$t" "$SCRIPT_DIR/../$t"; do
      [ -f "$cand" ] && found="$cand" && break 2
    done
  done
  if [ -n "$found" ]; then
    log "从离线包导入: $found"
    if [ "$DRY" = 1 ]; then run sh -c "gunzip -c '$found' | docker load"
    else
      gunzip -c "$found" | docker load || die "镜像导入失败: $found"
      ok "已导入: $tag"
    fi
    return 0
  fi
  die "缺少镜像 $tag，且未找到任何离线包（${tars[*]}）。请把离线镜像包放到本目录后重跑。" \
      "  群晖直连 Docker Hub 常有 x509 证书错误，务必用离线包，不要在线 pull。"
}
MYBOOKS_TAG="$(env_get MYBOOKS_IMAGE)"; [ -z "$MYBOOKS_TAG" ] && MYBOOKS_TAG="mybooks:4.9.0-build.03-full-autosplit"
MYNEXUS_TAG="$(env_get MYNEXUS_IMAGE)"; [ -z "$MYNEXUS_TAG" ] && MYNEXUS_TAG="poxenstudio/mynexus:latest"
ensure_image "$MYBOOKS_TAG" "mybooks-image-4.9.0-build.03-full-autosplit.tar.gz"
ensure_image "$MYNEXUS_TAG" "mynexus-image-latest.tar.gz"

# ============ 6. 停旧栈 + 改名（仅迁移）============
step "6/7 处理旧部署"
if [ "$MODE" = migrate ]; then
  if [ -f "$OLD_DIR/docker-compose.yml" ] || [ -f "$OLD_DIR/compose.yml" ]; then
    ok "旧目录执行 docker compose down"
    if [ "$DRY" = 1 ]; then run docker compose -f "$OLD_DIR/docker-compose.yml" down
    else (cd "$OLD_DIR" && docker compose down) || warn "compose down 有报错，继续兜底停容器"; fi
  fi
  if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$OLD_CONTAINER"; then
    run docker stop "$OLD_CONTAINER" || true
    run docker rm "$OLD_CONTAINER" || true
    ok "旧容器 $OLD_CONTAINER 已移除"
  else
    ok "旧容器 $OLD_CONTAINER 不存在"
  fi
  # 旧 mynexus 容器也先停掉：一是避免它继续往旧目录写库导致拷贝不一致，
  # 二是本栈 compose 会按新外置目录重建它。停掉不会丢数据，数据在 bind mount 目录里。
  if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx mynexus; then
    run docker stop mynexus || true
    run docker rm mynexus || true
    ok "旧容器 mynexus 已移除（数据保留在挂载目录，下一步迁移）"
  else
    ok "旧容器 mynexus 不存在"
  fi

  if [ -d "$OLD_DIR" ]; then
    if [ -e "${OLD_DIR}${BACKUP_SUFFIX}" ]; then
      warn "${OLD_DIR}${BACKUP_SUFFIX} 已存在，跳过改名"
    else
      run mv "$OLD_DIR" "${OLD_DIR}${BACKUP_SUFFIX}"
      ok "旧目录改名为 $(basename "$OLD_DIR")${BACKUP_SUFFIX}"
    fi
  else
    ok "旧目录不存在，无需改名"
  fi
else
  ok "全新安装，跳过旧部署处理"
fi

# ============ 6b. MyNexus 数据迁移（★无论哪种场景都要跑，绝不跳过）============
# 关键：即使上面判定为「全新安装」（比如旧容器已被手动删掉、只剩 deploy-stack.old），
# 也必须尝试迁移。否则旧目录里埋住的 AI 解析数据仍会丢。此逻辑幂等、可反复运行。
step "6b/7 迁移旧目录里的 MyNexus 数据（幂等）"
# 先停旧 mynexus 容器（若有）：避免它继续往旧目录写库导致拷贝不一致。
# 数据都在 bind mount 目录里，停容器不丢数据；compose up 会按新外置目录重建。
if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx mynexus; then
  run docker stop mynexus || true
  run docker rm mynexus || true
  ok "旧容器 mynexus 已移除（数据保留在挂载目录，随后迁移）"
fi
# 旧 deploy-stack.old 里被改名埋住的数据 → 外置目录
migrate_mynx_dir "$OLD_STACK_DIR/mynexus-data"   "$MYNX_DATA_DIR"   "MyNexus 数据(/data)"
migrate_mynx_dir "$OLD_STACK_DIR/mynexus-config" "$MYNX_CONFIG_DIR" "MyNexus 配置(/config)"
# 旧目录还没改名（用户直接覆盖解压、没留 .old）时也尝试从旧栈目录迁
if [ -d "$SCRIPT_DIR/mynexus-data" ] || [ -d "$SCRIPT_DIR/mynexus-config" ]; then
  migrate_mynx_dir "$SCRIPT_DIR/mynexus-data"   "$MYNX_DATA_DIR"   "MyNexus 数据(/data，未改名旧栈)"
  migrate_mynx_dir "$SCRIPT_DIR/mynexus-config" "$MYNX_CONFIG_DIR" "MyNexus 配置(/config，未改名旧栈)"
fi

# ============ 7. 启动 + 健康检查 ============
step "7/7 启动并健康检查"
# --force-recreate：升级到新镜像 tag 后必须强制重建容器，否则 compose 因配置 Hash 未变
# 而复用旧容器，导致运行的仍是旧镜像（历史上 build.10/build.11 版本不一致的根因）。
run docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" up -d --force-recreate
if [ "$DRY" = 1 ]; then
  run docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" ps
else
  # 等待容器起来（最多 40 秒）
  ok "等待容器启动..."
  sleep 5
  HEALTHY=0
  for i in $(seq 1 7); do
    ST_MB="$(docker inspect -f '{{.State.Status}}' mybooks 2>/dev/null || true)"
    ST_MX="$(docker inspect -f '{{.State.Status}}' mynexus 2>/dev/null || true)"
    if [ "$ST_MB" = running ] && [ "$ST_MX" = running ]; then HEALTHY=1; break; fi
    sleep 5
  done
  run docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" ps
  if [ "$HEALTHY" = 1 ]; then
    ok "两个容器均已启动（Status: running）"
  else
    warn "⚠ 容器未在预期时间内进入 running，请排查："
    log "    docker logs mybooks --tail 50"
    log "    docker logs mynexus --tail 50"
    log "    docker compose -f '$COMPOSE_FILE' ps"
    warn "常见原因：端口 9800/8443/3000 被占用、数据目录权限、镜像不完整。"
  fi
fi

log ""
log "==================== 部署完成 ===================="
log "  场景      : $([ "$MODE" = fresh ] && echo '全新安装' || echo '老用户迁移')"
log "  MyBooks   : http://你的NAS_IP:9800   (HTTPS: 8443)"
log "  MyNexus   : http://你的NAS_IP:3000   (首次 admin/admin，立刻改密码)"
log "  数据目录  : $DATA_DIR"
[ "$MODE" = migrate ] && log "  旧目录备份: ${OLD_DIR}${BACKUP_SUFFIX}"
log ""
log "下一步："
log "  1. 打开 https://你的NAS_IP:8443 设置页，确认 MyNexus 三项已自动填好"
log "  2. 若没填 Key：vi .env 填 LLM_API_KEY 和 AI_API_KEY，再 docker compose up -d"
log "  3. 顶部 AI 助手 / 书详情页 AI 伴读 均可用（麦克风语音输入需 HTTPS）"
log "  4. 语音首次用会下 whisper 模型（走 hf-mirror），可在 docker logs 看进度"
