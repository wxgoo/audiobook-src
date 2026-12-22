#!/usr/bin/env bash
# ============================================================================
# verify-production-build02.sh —— 4.8.0-build.02 换镜像后的生产验收
#
# 在 NAS 宿主机执行（需 docker / curl / python3）：
#   sh scripts/verify-production-build02.sh
#   BASE_URL=https://nas.ip:8443 OPDS_AUTH='opdsuser:pass' sh scripts/verify-production-build02.sh
#   CONTAINER=mybooks VER=4.9.0-build.03 sh scripts/verify-production-build02.sh
#
# 覆盖两项重点：
#   A. /opds2 的 Cache-Control: private, no-cache 与 metadata 分页字段
#   B. 邀请凭证轮换（容器内代码级自动验证；HTTP 层「旧凭证失效」需两个浏览器
#      会话手工做，步骤见 docs/4.8.0-build.02-交付与生产验证.md 第 3 节）
#
# 退出码：0 全部自动项通过；1 有失败项（逐项打印，不会一失败就静默退出）
# ============================================================================
set -uo pipefail

BASE_URL=${BASE_URL:-http://127.0.0.1:9800}
CONTAINER=${CONTAINER:-mybooks}
OPDS_AUTH=${OPDS_AUTH:-}          # 站点开启 OPDS 认证时填 user:pass
VER=${VER:-4.9.0-build.03}
FEED_PATH=${FEED_PATH:-}          # 空书库时手动指定分页端点，如 /opds2/nav/<hex>
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO=${REPO:-$(cd "$SCRIPT_DIR/.." && pwd)}

PASS=0
FAIL=0
ok()   { printf '  [OK]  %s\n' "$*"; PASS=$((PASS + 1)); }
bad()  { printf '  [X]   %s\n' "$*" >&2; FAIL=$((FAIL + 1)); }
step() { printf '\n==> %s\n' "$*"; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fetch() {  # fetch <url> <headers_file> <body_file> → stdout: http_code
    if [ -n "$OPDS_AUTH" ]; then
        curl -sS -k --max-time 30 -u "$OPDS_AUTH" \
             -D "$2" -o "$3" -w '%{http_code}' "$1"
    else
        curl -sS -k --max-time 30 \
             -D "$2" -o "$3" -w '%{http_code}' "$1"
    fi
}

printf 'BASE_URL=%s  CONTAINER=%s  VER=%s\n' "$BASE_URL" "$CONTAINER" "$VER"

# ---------- 0. 等待 tornado 真正就绪（防冷启动窗口误报 502） ----------
# 4.9.0-build.03 NAS 现场：换镜像后容器冷启动，nginx 先起来、tornado 还要
# 约 12 秒才监听 8000（STARTUP-TIMING total_ms）。验收脚本若在启动窗口内
# 发 /opds2/，nginx 会返回 502，而跑到第 3 步时 tornado 已 RUNNING，
# 报出「502 但 tornado RUNNING」的自相矛盾结果。这里先轮询容器内直连
# 8000（绕过 nginx），拿到 200 再继续，最多等 90 秒。
step "0/6  等待 tornado 就绪（容器内直连 8000，防冷启动 502）"
READY=0
for _i in $(seq 1 45); do
    _c=$(docker exec "$CONTAINER" sh -c \
         'curl -sS -o /dev/null -w "%{http_code}" --max-time 5 http://127.0.0.1:8000/opds2/' \
         2>/dev/null || echo 000)
    if [ "$_c" = "200" ]; then READY=1; break; fi
    sleep 2
done
if [ "$READY" -eq 1 ]; then
    ok "tornado 已就绪（第 ${_i} 次探测，直连 8000 = 200）"
else
    bad "等待 90s 后 tornado 直连仍非 200（最后 $_c）——查 docker logs 是否 import 崩溃"
fi

# ---------- 1. /opds2 根 feed：响应头与结构 ----------
step "1/6  /opds2 响应头（Cache-Control / Content-Type）"
CODE=$(fetch "$BASE_URL/opds2/" "$TMP/root.h" "$TMP/root.json" 2>/dev/null) || CODE="000"
if [ "$CODE" != "200" ]; then
    bad "GET /opds2/ 返回 $CODE（期望 200）。若 502：多为 tornado 冷启动窗口（本脚本 0/6 已等 90s，仍失败则查 docker logs）；若 401/403：填 OPDS_AUTH='user:pass'；若 404：确认已整包换镜像且设置页开启 OPDS 服务"
else
    if python3 - "$TMP/root.h" "$TMP/root.json" <<'PY'
import json, sys
body = open(sys.argv[2], encoding="utf-8", errors="replace").read()
if "not_installed" in body:
    raise AssertionError(
        "站点未初始化（not_installed）：所有 API 被前置检查拦下，请求没到 OPDS2 的 "
        "write_feed()。临时空容器需先完成安装向导，或把 "
        "/data/books/settings/auto.py 的 installed 置 True 后重启 tornado；"
        "这不是 Cache-Control 缺失")
h = open(sys.argv[1], encoding="utf-8", errors="replace").read().splitlines()
cc = [l.split(":", 1)[1].strip() for l in h if l.lower().startswith("cache-control:")]
ct = [l.split(":", 1)[1].strip() for l in h if l.lower().startswith("content-type:")]
assert cc, "响应缺少 Cache-Control 头"
last = cc[-1].lower()
assert "private" in last and "no-cache" in last, f"Cache-Control 不是 private, no-cache，实际: {cc[-1]!r}（检查 nginx 的 /opds2/ 专用段是否随镜像生效）"
assert ct and "application/opds+json" in ct[-1], f"Content-Type 不对: {ct}"
feed = json.load(open(sys.argv[2], encoding="utf-8"))
assert "@context" in feed and "metadata" in feed, "不是 OPDS 2.0 feed"
assert isinstance(feed.get("navigation"), list) and feed["navigation"], "根 feed 缺 navigation（无法定位分页端点）"
print("       Cache-Control:", cc[-1])
print("       Content-Type :", ct[-1])
PY
    then ok "根 feed 响应头与结构正确"
    else bad "根 feed 响应头或结构校验失败"
    fi
fi

# ---------- 2. 分页 feed：metadata 三字段 + last offset ----------
step "2/6  metadata 分页字段（numberOfItems / itemsPerPage / currentPage）"
if [ -z "$FEED_PATH" ] && [ -f "$TMP/root.json" ]; then
    FEED_PATH=$(python3 - "$TMP/root.json" "$BASE_URL" <<'PY'
import json, sys
from urllib.parse import urlparse
feed = json.load(open(sys.argv[1], encoding="utf-8"))
base = sys.argv[2].rstrip("/")
for l in feed.get("navigation", []):
    href = l.get("href", "")
    if href.startswith("/opds2/nav/"):
        print(href); break
    if href.startswith("http") and urlparse(href).path.startswith("/opds2/nav/"):
        print(urlparse(href).path); break
PY
    )
fi
if [ -z "$FEED_PATH" ]; then
    bad "根 feed 里没找到 /opds2/nav/ 分页端点（书库为空或 navigation 结构异常），可手动指定 FEED_PATH=/opds2/nav/<hex> 重跑"
else
    URL="$BASE_URL$FEED_PATH"
    C2=$(fetch "$URL" "$TMP/feed.h" "$TMP/feed.json" 2>/dev/null) || C2="000"
    if [ "$C2" != "200" ]; then
        bad "GET $FEED_PATH 返回 $C2（期望 200）"
    else
        if python3 - "$TMP/feed.h" "$TMP/feed.json" <<'PY'
import json, re, sys
from urllib.parse import urlsplit, parse_qs
h = open(sys.argv[1], encoding="utf-8", errors="replace").read().splitlines()
cc = [l.split(":", 1)[1].strip() for l in h if l.lower().startswith("cache-control:")]
assert cc and "private" in cc[-1].lower(), f"分页 feed 的 Cache-Control 不对: {cc}"
feed = json.load(open(sys.argv[2], encoding="utf-8"))
m = feed["metadata"]
for k in ("numberOfItems", "itemsPerPage", "currentPage"):
    assert k in m, f"metadata 缺 {k}"
    assert isinstance(m[k], int), f"metadata.{k} 不是整数: {m[k]!r}"
assert m["itemsPerPage"] > 0 and m["currentPage"] >= 1 and m["numberOfItems"] >= 0
links = feed.get("links", [])
last = next((l["href"] for l in links if l.get("rel") == "last"), None)
assert last, "links 缺 rel=last"
q = parse_qs(urlsplit(last).query)
want = max(0, (m["numberOfItems"] - 1) // m["itemsPerPage"] * m["itemsPerPage"])
got = int(q.get("offset", ["-1"])[0])
assert got == want, f"last offset 未页对齐: 期望 {want}, 实际 {got}"
print("       metadata:", {k: m[k] for k in ("numberOfItems", "itemsPerPage", "currentPage")})
print("       last     :", last)
PY
        then ok "metadata 三字段与 last offset 页对齐正确（$FEED_PATH）"
        else bad "metadata 分页校验失败"
        fi
    fi
fi

# ---------- 3. 容器内版本与发布清单 ----------
step "3/6  容器内运行期版本与发布清单"
IN_IMG=$(docker exec "$CONTAINER" \
         sh -c 'sed -n "s/^VERSION = \"\(.*\)\"/\1/p" /var/www/mybooks/webserver/version.py' 2>/dev/null || true)
if [ "$IN_IMG" = "$VER" ]; then ok "镜像内 version.py = $VER"
else bad "镜像内 version.py=${IN_IMG:-读不到}，期望 $VER（多半还在跑旧容器：docker load 不换容器，必须 --force-recreate）"; fi
IN_MF=$(docker exec "$CONTAINER" \
        python3 -c "import json;print(json.load(open('/var/www/mybooks/update/manifest.json',encoding='utf-8'))['revision'])" 2>/dev/null || true)
if [ "$IN_MF" = "$VER" ]; then ok "容器内 manifest.revision = $VER"
else bad "容器内 manifest.revision=${IN_MF:-读不到}，期望 $VER"; fi
# 【build.02 事故守卫】tornado 必须稳定 RUNNING。
# build.01 现场 tornado 因 import 崩溃反复 STARTING→exit 1，nginx 502，
# 但版本/manifest/nginx 段三项全过，验收脚本一度给出的 503 让人误判为开关问题。
# 这里直接读 supervisorctl，连续两次采样都 RUNNING 才算通过，并带上 uptime。
TORTO_STABLE=0
for _sample in 1 2; do
    _tstate=$(docker exec "$CONTAINER" supervisorctl status 2>/dev/null \
              | awk '$1=="mybooks:tornado"{print $2}')
    [ "$_tstate" = "RUNNING" ] || break
    TORTO_STABLE=$_sample
    [ "$_sample" -eq 1 ] && sleep 3
done
if [ "$TORTO_STABLE" -eq 2 ]; then ok "mybooks:tornado 稳定 RUNNING（两次采样）"
else
    bad "mybooks:tornado 未稳定运行（状态=${_tstate:-读不到}）——多半 import 崩溃，执行: docker logs --tail 60 $CONTAINER | grep -A20 ERROR"
fi

NGINX_SEG=$(docker exec "$CONTAINER" \
            sh -c 'grep -c "location ~ \^/opds2/" /etc/nginx/conf.d/mybooks.conf' 2>/dev/null || true)
if [ "${NGINX_SEG:-0}" -ge 1 ]; then ok "镜像内 nginx 含 /opds2/ 专用段（透传 Cache-Control）"
else bad "镜像内 nginx 缺 /opds2/ 专用段，Cache-Control 会被 expires 盖掉（须整包换镜像）"; fi

# ---------- 4. 容器内契约自测 ----------
step "4/6  容器内代码级契约自测（verify-build02.py）"
# 交付目录里没有源码树，契约脚本由 repack-delivery.sh 随包拷到脚本同目录；
# 在源码仓库里直接跑时则用 scripts/verify-build02.py。
CONTRACT=""
for c in "$SCRIPT_DIR/verify-build02.py" "$REPO/scripts/verify-build02.py"; do
    [ -f "$c" ] && CONTRACT="$c" && break
done
if [ -z "$CONTRACT" ]; then
    bad "找不到 verify-build02.py：把该文件放在本脚本同目录，或设置 REPO=/path/to/audiobook-src"
elif docker exec -e REPO_ROOT=/var/www/mybooks -i "$CONTAINER" python3 - \
        < "$CONTRACT" > "$TMP/contract.log" 2>&1; then
    tail -1 "$TMP/contract.log" | sed 's/^/       /'
    ok "容器内契约自测全过（邀请凭证轮换 / URL 校验 / Cache-Control / metadata / 版本一致性）"
else
    tail -5 "$TMP/contract.log" 2>/dev/null | sed 's/^/       /' >&2
    bad "容器内契约自测失败（详见上方输出）"
fi

# ---------- 5. 登录接口冒烟（提供凭据时执行） ----------
step "5/6  登录接口冒烟（POST /api/user/sign_in）"
# build.03 事故：正确密码登录抛 NameError(verified)，但前 4 步全过。
# 静态契约已守卫 verified/Reader 方法，这里再做一次真实 HTTP 冒烟；
#  NAS 上有可用账号时设置 LOGIN_USER / LOGIN_PASS 即可启用。
if [ -z "${LOGIN_USER:-}" ] || [ -z "${LOGIN_PASS:-}" ]; then
    echo "      跳过：设置 LOGIN_USER / LOGIN_PASS 后可验证正确密码登录不再 500"
else
    C5=$(curl -sS -k --max-time 30 -o "$TMP/login.json" -w '%{http_code}' \
         -H 'Content-Type: application/x-www-form-urlencoded' \
         --data-urlencode "username=$LOGIN_USER" \
         --data-urlencode "password=$LOGIN_PASS" \
         "$BASE_URL/api/user/sign_in" 2>/dev/null) || C5="000"
    if [ "$C5" != "200" ]; then
        bad "POST /api/user/sign_in 返回 $C5（期望 200；500 多半是 verified/Reader 方法引用崩了）"
    elif python3 - "$TMP/login.json" <<'PY'
import json, sys
body = json.load(open(sys.argv[1], encoding="utf-8", errors="replace"))
assert body.get("err") == "ok", body
PY
    then
        ok "登录接口返回 err=ok（verified 引用已修复）"
    else
        bad "登录接口响应非 ok: $(head -c 200 "$TMP/login.json")"
    fi
fi

# ---------- 手工项提醒 ----------
step "仍需人工确认（脚本无法替代）"
cat <<'TIP'
  1) 【重点】重新启用私人图书馆后，旧 invited 凭证立即失效：
     见 docs/4.8.0-build.02-交付与生产验证.md 第 3 节（两个浏览器会话 + 管理员改设置）。
  2) 「版本与更新」页显示 4.9.0-build.03，且提示需整包部署（requires_dist=true）。
  3) 邮箱收书设置可保存、书籍关联弹窗可打开（4.8.0 新功能前端产物）。
  4) 登录页手工试一次真实账号；自动冒烟需 LOGIN_USER / LOGIN_PASS 环境变量。
TIP

printf '\n结果：%d 项通过，%d 项失败\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
