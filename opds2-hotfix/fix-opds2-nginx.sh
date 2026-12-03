#!/usr/bin/env bash
# ============================================================================
# 修复 /opds2 被 nginx 回退到前端首页（表现为"服务器正在启动"）
#
# 原因：conf/nginx/mybooks.conf 的转发表尾正则是
#       location ~ ^/(api|get|read|opds|auth)/ {
#       "opds" 后面必须紧跟 "/"，所以 /opds2、/opds2/ 都匹配不到，
#       直接落到 server 级 try_files ... /index.html，返回 Nuxt 前端首页。
#
# 本脚本做的事情（幂等，可反复运行）：
#   1) 备份容器内 /etc/nginx/conf.d/mybooks.conf
#   2) 增加 location = /opds2 { rewrite ^ /opds2/ last; }
#   3) 正则改为 ^/(api|get|read|opds2?|auth)/
#   4) nginx -t 校验通过后才 reload nginx
#   5) 容器内自检 /opds2/，失败自动回滚
# 不动数据卷、不重建镜像、不重启容器。
#
# 用法：
#   bash fix-opds2-nginx.sh
#   CONTAINER=mybooks bash fix-opds2-nginx.sh
# ============================================================================
set -euo pipefail

log()  { printf '%s\n' "$*"; }
ok()   { printf '  [OK] %s\n' "$*"; }
warn() { printf '  [!] %s\n' "$*"; }
die()  { printf '  [X] %s\n' "$*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

command -v docker >/dev/null 2>&1 || die "找不到 docker 命令，请在能跑 docker 的账号下执行"

if [ -z "${CONTAINER:-}" ]; then
  CONTAINER="$(docker ps --format '{{.Names}}' | grep -E '^(mybooks|audiobook-mybooks)' | head -1 || true)"
  [ -n "$CONTAINER" ] || die "没找到 mybooks 容器；用 CONTAINER=<容器名> bash $0 指定"
fi
docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null | grep -q true \
  || die "容器 $CONTAINER 没在运行"

CONF="/etc/nginx/conf.d/mybooks.conf"
docker exec "$CONTAINER" sh -c "[ -f '$CONF' ]" \
  || die "容器内找不到 $CONF（请确认是 mybooks 镜像，不是别的容器）"

step "1/5 备份 nginx 配置"
STAMP="$(date +%Y%m%d-%H%M%S)"
BAK="$CONF.bak-opds2-$STAMP"
docker exec "$CONTAINER" cp "$CONF" "$BAK"
ok "已备份到 $BAK"

step "2/5 修改转发规则（幂等）"
docker exec -i "$CONTAINER" python3 - <<'PY'
import io, sys
p = "/etc/nginx/conf.d/mybooks.conf"
with io.open(p, "r", encoding="utf-8") as f:
    s = f.read()
orig = s

anchor = "    location = /opds {\n        rewrite ^ /opds/ last;\n    }\n"
addition = (
    "\n    # OPDS 2.0: /opds2 -> /opds2/，与 1.2 的 /opds 并存\n"
    "    location = /opds2 {\n"
    "        rewrite ^ /opds2/ last;\n"
    "    }\n"
)
if "location = /opds2 {" not in s:
    if anchor not in s:
        sys.exit("ERROR: 找不到 /opds 的 location 锚点，未做修改")
    s = s.replace(anchor, anchor + addition, 1)
    print("  [OK] 已加 location = /opds2")

old_re = "location ~ ^/(api|get|read|opds|auth)/ {"
new_re = "location ~ ^/(api|get|read|opds2?|auth)/ {"
if old_re in s:
    s = s.replace(old_re, new_re, 1)
    print("  [OK] 转发正则已加入 opds2")
elif new_re in s:
    print("  [OK] 转发正则已包含 opds2，跳过")
else:
    sys.exit("ERROR: 找不到转发正则 location ~ ^/(api|get|read|opds|auth)/")

if s != orig:
    with io.open(p, "w", encoding="utf-8") as f:
        f.write(s)
    print("  [OK] 配置已写入")
else:
    print("  [OK] 无需改动，已是修复后状态")
PY

step "3/5 nginx 语法校验"
if ! docker exec "$CONTAINER" nginx -t; then
  warn "校验失败，自动回滚"
  docker exec "$CONTAINER" cp "$BAK" "$CONF"
  die "nginx 配置校验失败，已回滚；请检查容器环境"
fi
ok "nginx -t 通过"

step "4/5 热重载 nginx"
if docker exec "$CONTAINER" supervisorctl status nginx 2>/dev/null | grep -q RUNNING; then
  docker exec "$CONTAINER" supervisorctl restart nginx
else
  docker exec "$CONTAINER" nginx -s reload
fi
ok "nginx 已重载"

step "5/5 容器内自检"
CODE="$(docker exec "$CONTAINER" sh -c "curl -sS -o /dev/null -w '%{http_code}' http://127.0.0.1/opds2/ 2>/dev/null || echo 000")"
# 200/401 = OPDS2 已装好；404 = 请求已到达 tornado 但后端 opds2.py 未装（nginx 修复本身成功）；
# 只有 000/5xx 才说明 nginx 转发仍有问题，此时才回滚。
case "$CODE" in
  200|401)
    ok "容器内 /opds2/ 返回 $CODE，OPDS 2.0 已可用"
    ;;
  404)
    ok "容器内 /opds2/ 返回 404 —— nginx 转发已生效（不再是前端首页）"
    warn "后端 opds2.py 尚未安装，请再跑一次页内热更 / onekey-update.sh 安装 OPDS 2.0 代码"
    ;;
  *)
    warn "自检返回 $CODE，nginx 转发可能仍有问题，尝试自动回滚"
    docker exec "$CONTAINER" cp "$BAK" "$CONF"
    docker exec "$CONTAINER" nginx -s reload || true
    die "自检未通过，已回滚"
    ;;
esac

echo
ok "修复完成。现在从 NAS 外部访问 https://annybook.synology.me:88/opds2/ 应弹出登录框或返回 OPDS JSON。"
log "如需回滚：docker exec $CONTAINER cp '$BAK' '$CONF' && docker exec $CONTAINER nginx -s reload"
