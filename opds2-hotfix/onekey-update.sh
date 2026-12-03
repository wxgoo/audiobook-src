#!/usr/bin/env bash
# ============================================================================
# OPDS 2.0 一键热更（audiobook-deploy 4.7.0-build.09 / mybooks 定制版）
#
# 用法：把这一个文件上传到 NAS 任意目录，然后：
#   bash apply-opds2.sh                # 安装/升级 OPDS 2.0（默认）
#   bash apply-opds2.sh --rollback     # 回滚到安装前状态
#   bash apply-opds2.sh --check        # 只检查当前状态，不改任何东西
#
# 可选环境变量（一般不用填，脚本会自动探测）：
#   CONTAINER=mybooks                  # 指定容器名
#   HTTP_PORT=9800                     # 指定宿主机 HTTP 端口（验收用）
#   CODE_DIR=/var/www/mybooks          # 容器内项目根
#
# 做了什么：备份原 __init__.py → 写入 opds2.py + 改好的 __init__.py →
#           python3 语法预检 → supervisorctl restart mybooks:tornado → HTTP 验收。
# 不重建镜像、不动 nginx、不动数据；失败会自动回滚。
# ============================================================================
set -euo pipefail

log()  { printf '%s\n' "$*"; }
ok()   { printf '  [OK] %s\n' "$*"; }
warn() { printf '  [!] %s\n' "$*"; }
die()  { printf '  [X] %s\n' "$*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

MODE="apply"
case "${1:-}" in
  --rollback) MODE="rollback" ;;
  --check)    MODE="check" ;;
  -h|--help)  sed -n '2,22p' "$0"; exit 0 ;;
  "")         ;;
  *)          die "未知参数: $1（可用 --rollback / --check / -h）" ;;
esac

# ---------- 前置 ----------
step "前置检查"
command -v docker >/dev/null 2>&1 || die "找不到 docker 命令，请在能跑 docker 的账号下执行"

if [ -z "${CONTAINER:-}" ]; then
  CONTAINER="$(docker ps --format '{{.Names}}' | grep -E '^(mybooks|audiobook-mybooks)' | head -1 || true)"
  [ -n "$CONTAINER" ] || die "没找到 mybooks 容器；用 CONTAINER=<容器名> bash $0 指定"
fi
docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null | grep -q true \
  || die "容器 $CONTAINER 没在运行"

CODE_DIR="${CODE_DIR:-/var/www/mybooks}"
HANDLERS="$CODE_DIR/webserver/handlers"
docker exec "$CONTAINER" sh -c "[ -d '$HANDLERS' ]" \
  || die "容器内找不到 $HANDLERS（用 CODE_DIR=... 指定项目根）"

if [ -z "${HTTP_PORT:-}" ]; then
  HTTP_PORT="$(docker port "$CONTAINER" 80/tcp 2>/dev/null | grep -E '0\.0\.0\.0|::' | head -1 | sed 's/.*://' || true)"
  [ -n "$HTTP_PORT" ] || HTTP_PORT="9800"
fi
ok "容器=$CONTAINER  源码=$HANDLERS  HTTP端口=$HTTP_PORT  模式=$MODE"

# ---------- 仅检查 ----------
if [ "$MODE" = "check" ]; then
  step "当前状态"
  docker exec "$CONTAINER" sh -c "ls -l '$HANDLERS/opds2.py' '$HANDLERS/__init__.py.bak-opds2' 2>/dev/null" \
    && ok "检测到 OPDS 2.0 已安装（或有备份）" || warn "未检测到 OPDS 2.0 文件，当前应为原始 1.2 状态"
  echo "验收地址: http://<NAS_IP>:$HTTP_PORT/opds2"
  exit 0
fi

# ---------- 回滚 ----------
if [ "$MODE" = "rollback" ]; then
  step "回滚"
  docker exec "$CONTAINER" sh -c "[ -f '$HANDLERS/__init__.py.bak-opds2' ]" \
    || die "找不到备份 $HANDLERS/__init__.py.bak-opds2，无可回滚内容"
  docker exec "$CONTAINER" sh -c "cp '$HANDLERS/__init__.py.bak-opds2' '$HANDLERS/__init__.py' && rm -f '$HANDLERS/opds2.py'"
  ok "已恢复原 __init__.py 并移除 opds2.py"
  docker exec "$CONTAINER" sh -c "python3 -m py_compile '$HANDLERS/__init__.py'" 2>/dev/null || warn "回滚后语法预检跳过"
  step "重启 tornado"
  docker exec "$CONTAINER" supervisorctl restart mybooks:tornado
  ok "回滚完成，OPDS 2.0 已下线，1.2（/opds）不受影响"
  exit 0
fi

# ---------- 安装/升级 ----------
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

step "1/6 释放内嵌文件"
cat > "$TMP/opds2.py" <<'OPDS2_B64_EOF'
'IyEvdXNyL2Jpbi9lbnYgcHl0aG9uMwojIHZpbTpmaWxlZW5jb2Rpbmc9VVRGLTg6dHM9NDpzdz00'
'OnN0YTpldDpzdHM9NDphaQojIFBveGVuU3R1ZGlvQDIwMjYKIiIiT1BEUyAyLjAgKGFwcGxpY2F0'
'aW9uL29wZHMranNvbikg5pyN5Yqh56uv6YCC6YWN5bGC44CCCgrorr7orqHljp/liJnvvJrlrozl'
'hajlpI3nlKggYGB3ZWJzZXJ2ZXIvaGFuZGxlcnMvb3Bkcy5weWBgIChPUERTIDEuMiBBdG9tKSDn'
'moTmlbDmja7mn6Xor6LjgIEK6Ym05p2D44CB6Zeo56aB5LiO54mI5p2D5LiL5p625oum5oiq77yM'
'5Y+q5paw5aKe5LiA5bGCIEpTT04g5Y2P6K6u6L6T5Ye677yb5q+P5pys5Lmm55qEIGxpbmtzIOmH'
'jOW4puS4igrmjIflkJHlhoXnva4gTXlSZWFkZXIg55qE44CM5rWB5byP6ZiF6K+744CN5YWl5Y+j'
'77yMUmVhZGVzdCAvIGZvbGlhdGUgLyDmnIjor7vnrYkgT1BEUyAyLjAK5a6i5oi356uv5omT5byA'
'5Y2z5Y+v5Zyo57q/6YCQ6aG16ZiF6K+777yM5peg6ZyA5pW05pys5LiL6L295Yiw5pys5Zyw5YaN'
'5omT5byA44CCCgrlr7nlpJbot6/nlLHvvIjliY3nvIAgL29wZHMy77yM5LiOIDEuMiDnmoQgL29w'
'ZHMg5bm25a2Y44CB5LqS5LiN5bmy5omw77yJ77yaCiAgICAvb3BkczIgICAgICAgICAgICAgICAg'
'ICAgICAgICAgIOaguSBmZWVk77ya5a+86IiqICsg5pyA5paw5LmmICsg5pCc57Si5qih5p2/CiAg'
'ICAvb3BkczIvbmF2LzxoZXg+ICAgICAgICAgICAgICAgIOWvvOiIqu+8iOWFqOmDqOS5puaMieag'
'h+mimC/mnIDmlrDjgIHmjInliIbnsbvmtY/op4jvvIkKICAgIC9vcGRzMi9jYXRlZ29yeS88Y2F0'
'Pi88d2hpY2g+ICAg5YiG57G75p2h55uuCiAgICAvb3BkczIvY2F0ZWdvcnlncm91cC88Y2F0Pi88'
'dz4gIOWIhuexu+mmluWtl+avjeWIhue7hAogICAgL29wZHMyL3NlYXJjaC88cXVlcnk+ICAgICAg'
'ICAgICDmkJzntKIKICAgIC9vcGRzMi9zZWFyY2g/cT08cXVlcnk+ICAgICAgICAg5pCc57Si77yI'
'5p+l6K+i5Y+C5pWw5YaZ5rOV77yM5YW85a656YOo5YiG5a6i5oi356uv77yJCgrpibTmnYPkuI7l'
'ronlhajvvJoKICAgIC0g6Lev55Sx5LulIC9vcGRzIOW8gOWktO+8jEJhc2VIYW5kbGVyLnNob3Vs'
'ZF9iZV9sb2dnZWRfaW4oKSDkvJroh6rliqjlm54KICAgICAgNDAxICsgV1dXLUF1dGhlbnRpY2F0'
'ZTogQmFzaWMgcmVhbG09Ik15Qm9va3Mi77yM5a6i5oi356uv5Y+v55u05o6l5aGr6LSm5Y+377yb'
'CiAgICAtIEVOQUJMRV9PUERTX1NFUlZJQ0U9ZmFsc2Ug5pe26L+U5ZueIDUwM++8jOS4jiAxLjIg'
'6KGM5Li65LiA6Ie077ybCiAgICAtIOeJiOadg+S4i+aetuS5puOAgeeLrOacrOS5pu+8iHNvbGXv'
'vInlnKjnm67lvZXpmLbmrrXlsLHliZTpmaTvvIzkuIvovb3nm7Tpk77ku43nlLEgQmFzZUhhbmRs'
'ZXIg6Zeo56aB5YWc5bqV77ybCiAgICAtIOaJgOaciei+k+WHuui1sCBKU09O77yM5LiN5a2Y5Zyo'
'IFhNTCDms6jlhaXpo47pmanvvJtjb21tZW50cyDnu5/kuIDovaznuq/mlofmnKzjgIIKIiIiCgpp'
'bXBvcnQganNvbgoKZnJvbSBjYWxpYnJlIGltcG9ydCBndWVzc190eXBlCmZyb20gY2FsaWJyZS51'
'dGlscy5kYXRlIGltcG9ydCBhc191dGMKZnJvbSBseG1sIGltcG9ydCBodG1sIGFzIGx4bWxfaHRt'
'bApmcm9tIHRvcm5hZG8gaW1wb3J0IHdlYgoKZnJvbSB3ZWJzZXJ2ZXIgaW1wb3J0IGxvYWRlcgpm'
'cm9tIHdlYnNlcnZlci5pMThuIGltcG9ydCBfCmZyb20gd2Vic2VydmVyLmNvbnN0YW50cyBpbXBv'
'cnQgKAogICAgQ0FMSUJSRV9DT0xVTU5fQ0FURUdPUlksCiAgICBDQUxJQlJFX0NPTFVNTl9FWFRf'
'TElOSywKICAgIENBTElCUkVfQ09MVU1OX0ZPTERFUiwKICAgIENBTElCUkVfQ09MVU1OX0xPQ0FU'
'SU9OLAopCmZyb20gd2Vic2VydmVyLmhhbmRsZXJzLm9wZHMgaW1wb3J0ICgKICAgIE9wZHNIYW5k'
'bGVyLAogICAgT2Zmc2V0cywKICAgIGNhdGVnb3J5X2Rpc3BsYXlfbmFtZSwKICAgIGN1c3RvbV9m'
'aWVsZHNfdG9fZGlzcGxheSwKICAgIGRlZmF1bHRfZmVlZF90aXRsZSwKICAgIGZpcnN0X2NoYXIs'
'CiAgICBoZXhsaWZ5LAogICAgdW5oZXhsaWZ5LAopCmZyb20gd2Vic2VydmVyLnNlcnZpY2VzIGlt'
'cG9ydCBib29rX3Rha2Vkb3duCgpDT05GID0gbG9hZGVyLmdldF9zZXR0aW5ncygpCgojIE9QRFMg'
'Mi4wIOWumOaWueWqkuS9k+exu+Wei++8iGZvbGlhdGUtanMg55qEIGlzT1BEU0NhdGFsb2coKSDk'
'uZ/orqTov5nkuKrlgLzvvIkKT1BEUzJfVFlQRSA9ICJhcHBsaWNhdGlvbi9vcGRzK2pzb24iCk9Q'
'RFMyX0NPTlRFWFQgPSAiaHR0cHM6Ly9vcGRzLXNwZWMub3JnL29wZHMuanNvbmxkIgoKIyDojrfl'
'j5bpk77mjqUgcmVs77yab3Blbi1hY2Nlc3Mg5pivIE9QRFMgMi4wIOmHjOOAjOWPr+ebtOaOpeS4'
'i+i9veOAjeeahOagh+WHhiByZWzvvIwKIyBmb2xpYXRlLWpzIC8gUmVhZGVzdCDkvJrmja7mraTo'
'r4bliKvkuLogcHVibGljYXRpb24g5bm25o+Q5L6b5Zyo57q/6ZiF6K+744CCClJFTF9BQ1EgPSAi'
'aHR0cDovL29wZHMtc3BlYy5vcmcvYWNxdWlzaXRpb24vb3Blbi1hY2Nlc3MiClJFTF9JTUFHRSA9'
'ICJodHRwOi8vb3Bkcy1zcGVjLm9yZy9pbWFnZSIKUkVMX1RIVU1CID0gImh0dHA6Ly9vcGRzLXNw'
'ZWMub3JnL2ltYWdlL3RodW1ibmFpbCIKUkVMX0dST1VQQ0FUID0gImh0dHA6Ly9vcGRzLXNwZWMu'
'b3JnL2dyb3VwIgoKQkFTRSA9ICIvb3BkczIiCgoKIyAtLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0t'
'LS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0KIyDlt6Xl'
'hbflh73mlbAKIyAtLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0t'
'LS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0KZGVmIGlzbzg2MDEoZHQpOgogICAgIiIiY2Fs'
'aWJyZSDnmoQgZGF0ZXRpbWUg4oaSIE9QRFMgMi4wIOimgeaxgueahCBJU08tODYwMSBVVEMg5a2X'
'56ym5Liy44CCIiIiCiAgICBpZiBkdCBpcyBOb25lOgogICAgICAgIHJldHVybiBOb25lCiAgICB0'
'cnk6CiAgICAgICAgcmV0dXJuIGFzX3V0YyhkdCkuc3RyZnRpbWUoIiVZLSVtLSVkVCVIOiVNOiVT'
'WiIpCiAgICBleGNlcHQgRXhjZXB0aW9uOgogICAgICAgIHJldHVybiBOb25lCgoKZGVmIGZpZWxk'
'KGl0ZW0sIGZtLCBrZXksIGRlZmF1bHQ9Tm9uZSk6CiAgICAiIiLlronlhajor7vlj5YgRklFTERf'
'TUFQIOWtl+aute+8jOe8uuWIl+aXtui/lOWbnum7mOiupOWAvOiAjOS4jeaYr+aKm+mUmeOAgiIi'
'IgogICAgdHJ5OgogICAgICAgIHJldHVybiBpdGVtW2ZtW2tleV1dCiAgICBleGNlcHQgKEtleUVy'
'cm9yLCBJbmRleEVycm9yLCBUeXBlRXJyb3IpOgogICAgICAgIHJldHVybiBkZWZhdWx0CgoKZGVm'
'IHBsYWluX3RleHQocmF3KToKICAgICIiIuaKiiBjYWxpYnJlIOeahCBIVE1MIOivhOiuuuWOi+aI'
'kOe6r+aWh+acrOaRmOimge+8jOmBv+WFjeaKiuagh+etvuW4pui/myBKU09OIHN1bW1hcnnjgIIi'
'IiIKICAgIGlmIG5vdCByYXc6CiAgICAgICAgcmV0dXJuIE5vbmUKICAgIHRyeToKICAgICAgICBy'
'ZXR1cm4gbHhtbF9odG1sLmZyYWdtZW50X2Zyb21zdHJpbmcoIjxkaXY+JXM8L2Rpdj4iICUgcmF3'
'KS50ZXh0X2NvbnRlbnQoKS5zdHJpcCgpIG9yIE5vbmUKICAgIGV4Y2VwdCBFeGNlcHRpb246CiAg'
'ICAgICAgcmV0dXJuIHN0cihyYXcpLnN0cmlwKCkgb3IgTm9uZQoKCmRlZiB1cmxfZm9yKG5hbWUs'
'ICoqa3cpOgogICAgdXJscyA9IHsKICAgICAgICAib3BkczIiOiBCQVNFLAogICAgICAgICJuYXYi'
'OiBCQVNFICsgIi9uYXYvJSh3aGljaClzIiwKICAgICAgICAiY2F0ZWdvcnkiOiBCQVNFICsgIi9j'
'YXRlZ29yeS8lKGNhdGVnb3J5KXMvJSh3aGljaClzIiwKICAgICAgICAiY2F0ZWdvcnlncm91cCI6'
'IEJBU0UgKyAiL2NhdGVnb3J5Z3JvdXAvJShjYXRlZ29yeSlzLyUod2hpY2gpcyIsCiAgICAgICAg'
'InNlYXJjaCI6IEJBU0UgKyAiL3NlYXJjaC8lKHF1ZXJ5KXMiLAogICAgfQogICAgcmV0dXJuIHVy'
'bHNbbmFtZV0gJSBrdwoKCmRlZiBuYXZfbGluayhocmVmLCB0aXRsZSwgcmVsPU5vbmUsIHR5cGVf'
'PU9QRFMyX1RZUEUsICoqZXh0cmEpOgogICAgbGluayA9IHsiaHJlZiI6IGhyZWYsICJ0aXRsZSI6'
'IHRpdGxlLCAidHlwZSI6IHR5cGVffQogICAgaWYgcmVsOgogICAgICAgIGxpbmtbInJlbCJdID0g'
'cmVsCiAgICBsaW5rLnVwZGF0ZShleHRyYSkKICAgIHJldHVybiBsaW5rCgoKZGVmIHB1YmxpY2F0'
'aW9uKGl0ZW0sIGRiLCB1cGRhdGVkLCBwcmVmaXgpOgogICAgIiIi5oqK5LiA5p2hIGNhbGlicmUg'
'5Lmm6K6w5b2V6L2s5oiQIE9QRFMgMi4wIFB1YmxpY2F0aW9uIOWvueixoeOAgiIiIgogICAgZm0g'
'PSBkYi5GSUVMRF9NQVAKICAgIGJpZCA9IGZpZWxkKGl0ZW0sIGZtLCAiaWQiKQogICAgdGl0bGUg'
'PSBmaWVsZChpdGVtLCBmbSwgInRpdGxlIikgb3IgXygiVW5rbm93biIpCiAgICBhdXRob3JzID0g'
'ZmllbGQoaXRlbSwgZm0sICJhdXRob3JzIikgb3IgIiIKICAgIGF1dGhvcl9saXN0ID0gW3sibmFt'
'ZSI6IGEucmVwbGFjZSgifCIsICIsIil9IGZvciBhIGluIGF1dGhvcnMuc3BsaXQoIiwiKSBpZiBh'
'XQoKICAgIG1ldGEgPSB7CiAgICAgICAgImlkZW50aWZpZXIiOiAidXJuOnV1aWQ6JXMiICUgKGZp'
'ZWxkKGl0ZW0sIGZtLCAidXVpZCIpIG9yIGJpZCksCiAgICAgICAgInRpdGxlIjogdGl0bGUsCiAg'
'ICAgICAgImF1dGhvciI6IGF1dGhvcl9saXN0LAogICAgICAgICJtb2RpZmllZCI6IGlzbzg2MDEo'
'dXBkYXRlZCksCiAgICAgICAgInB1Ymxpc2hlZCI6IGlzbzg2MDEoZmllbGQoaXRlbSwgZm0sICJ0'
'aW1lc3RhbXAiKSksCiAgICB9CgogICAgdGFncyA9IGZpZWxkKGl0ZW0sIGZtLCAidGFncyIpIG9y'
'ICIiCiAgICBzdWJqZWN0cyA9IFt7Im5hbWUiOiB0LnN0cmlwKCl9IGZvciB0IGluIHRhZ3Muc3Bs'
'aXQoIiwiKSBpZiB0LnN0cmlwKCldCiAgICBpZiBzdWJqZWN0czoKICAgICAgICBtZXRhWyJzdWJq'
'ZWN0Il0gPSBzdWJqZWN0cwoKICAgIHNlcmllcyA9IGZpZWxkKGl0ZW0sIGZtLCAic2VyaWVzIikK'
'ICAgIGlmIHNlcmllczoKICAgICAgICB0cnk6CiAgICAgICAgICAgIHBvc2l0aW9uID0gZmxvYXQo'
'ZmllbGQoaXRlbSwgZm0sICJzZXJpZXNfaW5kZXgiLCAwKSBvciAwKQogICAgICAgIGV4Y2VwdCAo'
'VHlwZUVycm9yLCBWYWx1ZUVycm9yKToKICAgICAgICAgICAgcG9zaXRpb24gPSAwCiAgICAgICAg'
'bWV0YVsic2VyaWVzIl0gPSB7Im5hbWUiOiBzZXJpZXMsICJwb3NpdGlvbiI6IHBvc2l0aW9ufQoK'
'ICAgIHN1bW1hcnkgPSBwbGFpbl90ZXh0KGZpZWxkKGl0ZW0sIGZtLCAiY29tbWVudHMiKSkKICAg'
'IGlmIHN1bW1hcnk6CiAgICAgICAgbWV0YVsic3VtbWFyeSJdID0gc3VtbWFyeQoKICAgIGxpbmtz'
'ID0gW10KICAgIGZvcm1hdHMgPSBbZi5zdHJpcCgpLmxvd2VyKCkgZm9yIGYgaW4gKGZpZWxkKGl0'
'ZW0sIGZtLCAiZm9ybWF0cyIpIG9yICIiKS5zcGxpdCgiLCIpIGlmIGYuc3RyaXAoKV0KICAgIGZv'
'ciBmbXQgaW4gZm9ybWF0czoKICAgICAgICBtaW1lID0gZ3Vlc3NfdHlwZSgiYS4iICsgZm10KVsw'
'XQogICAgICAgIGlmIG5vdCBtaW1lOgogICAgICAgICAgICBjb250aW51ZQogICAgICAgIGxpbmtz'
'LmFwcGVuZCh7CiAgICAgICAgICAgICJyZWwiOiBSRUxfQUNRLAogICAgICAgICAgICAiaHJlZiI6'
'ICIlcy9hcGkvYm9vay8lcy4lcz9mcm9tPW9wZHMiICUgKHByZWZpeCwgYmlkLCBmbXQpLAogICAg'
'ICAgICAgICAidHlwZSI6IG1pbWUsCiAgICAgICAgICAgICJ0aXRsZSI6IGZtdC51cHBlcigpLAog'
'ICAgICAgIH0pCgogICAgIyDmtYHlvI/pmIXor7vlhaXlj6PvvJrlrqLmiLfnq6/ngrnlvIDljbPl'
'nKjlhoXnva4gTXlSZWFkZXIg6YeM6YCQ6aG15Yqg6L2977yb5Y2z5L6/5a6i5oi356uv5LiN5pSv'
'5oyBCiAgICAjIHByZXZpZXfvvIzkuZ/kvJrnlKjkuIrpnaLnmoQgZXB1YiDojrflj5bpk77mjqXo'
'vrnkuIvovrnop6PmnpDvvIhmb2xpYXRlIOeahOa1geW8j+mYheivu+aooeW8j++8ieOAggogICAg'
'c3RyZWFtX2ZtdCA9ICJlcHViIiBpZiAiZXB1YiIgaW4gZm9ybWF0cyBlbHNlIChmb3JtYXRzWzBd'
'IGlmIGZvcm1hdHMgZWxzZSAiZXB1YiIpCiAgICBsaW5rcy5hcHBlbmQoewogICAgICAgICJyZWwi'
'OiAicHJldmlldyIsCiAgICAgICAgImhyZWYiOiAiJXMvcmVhZGVyeC9vcGVuP2Jvb2tJZD0lcyZm'
'b3JtYXQ9JXMiICUgKHByZWZpeCwgYmlkLCBzdHJlYW1fZm10KSwKICAgICAgICAidHlwZSI6ICJ0'
'ZXh0L2h0bWwiLAogICAgICAgICJ0aXRsZSI6IF8oIlN0cmVhbSByZWFkIiksCiAgICB9KQogICAg'
'bGlua3MuYXBwZW5kKHsKICAgICAgICAicmVsIjogImh0dHA6Ly9vcGRzLXNwZWMub3JnL2FjcXVp'
'c2l0aW9uL3JlYWQtaW4tYnJvd3NlciIsCiAgICAgICAgImhyZWYiOiAiJXMvYXBpL2Jvb2svJXMv'
'cmVhZCIgJSAocHJlZml4LCBiaWQpLAogICAgICAgICJ0eXBlIjogInRleHQvaHRtbCIsCiAgICAg'
'ICAgInRpdGxlIjogXygiUmVhZCBpbiBicm93c2VyIiksCiAgICB9KQogICAgbGlua3MuYXBwZW5k'
'KHsKICAgICAgICAicmVsIjogImFsdGVybmF0ZSIsCiAgICAgICAgImhyZWYiOiAiJXMvYXBpL2Jv'
'b2svJXMiICUgKHByZWZpeCwgYmlkKSwKICAgICAgICAidHlwZSI6ICJ0ZXh0L2h0bWwiLAogICAg'
'ICAgICJ0aXRsZSI6IF8oIkJvb2sgZGV0YWlsIiksCiAgICB9KQoKICAgIGltYWdlcyA9IFsKICAg'
'ICAgICB7ImhyZWYiOiAiJXMvZ2V0L3RodW1iXzI0MF8zMjAvJXMuanBnP3NpemU9MjQweDMyMCIg'
'JSAocHJlZml4LCBiaWQpLAogICAgICAgICAidHlwZSI6ICJpbWFnZS9qcGVnIiwgInJlbCI6IFJF'
'TF9JTUFHRX0sCiAgICAgICAgeyJocmVmIjogIiVzL2dldC90aHVtYl8xMjBfMjAwLyVzLmpwZz9z'
'aXplPTEyMHgyMDAiICUgKHByZWZpeCwgYmlkKSwKICAgICAgICAgInR5cGUiOiAiaW1hZ2UvanBl'
'ZyIsICJyZWwiOiBSRUxfVEhVTUJ9LAogICAgXQoKICAgIHJldHVybiB7Im1ldGFkYXRhIjogbWV0'
'YSwgImxpbmtzIjogbGlua3MsICJpbWFnZXMiOiBpbWFnZXN9CgoKIyAtLS0tLS0tLS0tLS0tLS0t'
'LS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0t'
'LS0KIyBIYW5kbGVyCiMgLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0t'
'LS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tCmNsYXNzIE9wZHMySGFuZGxlcihPcGRz'
'SGFuZGxlcik6CiAgICAiIiLnu6fmib8gT3Bkc0hhbmRsZXLvvIznm7TmjqXlpI3nlKggY2hlY2tf'
'b3Bkc19lbmFibGVkIC8g5p+l6K+iIC8g6Ym05p2D5LiK5LiL5paH44CCIiIiCgogICAgZGVmIHdy'
'aXRlX2ZlZWQoc2VsZiwgZmVlZCwgdXBkYXRlZD1Ob25lKToKICAgICAgICBpZiB1cGRhdGVkIGlz'
'IG5vdCBOb25lOgogICAgICAgICAgICBzZWxmLnNldF9oZWFkZXIoIkxhc3QtTW9kaWZpZWQiLCBz'
'ZWxmLmxhc3RfbW9kaWZpZWQodXBkYXRlZCkpCiAgICAgICAgc2VsZi5zZXRfaGVhZGVyKCJDb250'
'ZW50LVR5cGUiLCBPUERTMl9UWVBFICsgIjsgY2hhcnNldD1VVEYtOCIpCiAgICAgICAgc2VsZi53'
'cml0ZShqc29uLmR1bXBzKGZlZWQsIGVuc3VyZV9hc2NpaT1GYWxzZSkpCgogICAgZGVmIGJhc2Vf'
'ZmVlZChzZWxmLCB0aXRsZSwgaWRfLCB1cGRhdGVkLCBsaW5rcz1Ob25lKToKICAgICAgICByZXR1'
'cm4gewogICAgICAgICAgICAiQGNvbnRleHQiOiBPUERTMl9DT05URVhULAogICAgICAgICAgICAi'
'bWV0YWRhdGEiOiB7CiAgICAgICAgICAgICAgICAidGl0bGUiOiB0aXRsZSwKICAgICAgICAgICAg'
'ICAgICJpZCI6IGlkXywKICAgICAgICAgICAgICAgICJtb2RpZmllZCI6IGlzbzg2MDEodXBkYXRl'
'ZCksCiAgICAgICAgICAgIH0sCiAgICAgICAgICAgICJsaW5rcyI6IGxpbmtzIG9yIFtdLAogICAg'
'ICAgIH0KCiAgICBkZWYgcGFnaW5hdGlvbl9saW5rcyhzZWxmLCBwYWdlX3VybCwgb2Zmc2V0cywg'
'dXBfdXJsKToKICAgICAgICBsaW5rcyA9IFsKICAgICAgICAgICAgbmF2X2xpbmsoQkFTRSwgXygi'
'U3RhcnQiKSwgcmVsPSJzdGFydCIpLAogICAgICAgICAgICBuYXZfbGluayh1cF91cmwgb3IgQkFT'
'RSwgXygiVXAiKSwgcmVsPSJ1cCIpLAogICAgICAgICAgICBuYXZfbGluayhwYWdlX3VybCwgXygi'
'U2VsZiIpLCByZWw9InNlbGYiKSwKICAgICAgICAgICAgbmF2X2xpbmsocGFnZV91cmwgKyAiP29m'
'ZnNldD0wIiwgXygiRmlyc3QiKSwgcmVsPSJmaXJzdCIpLAogICAgICAgICAgICBuYXZfbGluayhw'
'YWdlX3VybCArICI/b2Zmc2V0PSVkIiAlIG9mZnNldHMubGFzdF9vZmZzZXQsIF8oIkxhc3QiKSwg'
'cmVsPSJsYXN0IiksCiAgICAgICAgXQogICAgICAgIGlmIG9mZnNldHMub2Zmc2V0ID4gMDoKICAg'
'ICAgICAgICAgbGlua3MuYXBwZW5kKG5hdl9saW5rKHBhZ2VfdXJsICsgIj9vZmZzZXQ9JWQiICUg'
'b2Zmc2V0cy5wcmV2aW91c19vZmZzZXQsIF8oIlByZXZpb3VzIiksIHJlbD0icHJldmlvdXMiKSkK'
'ICAgICAgICBpZiBvZmZzZXRzLm5leHRfb2Zmc2V0ID4gLTE6CiAgICAgICAgICAgIGxpbmtzLmFw'
'cGVuZChuYXZfbGluayhwYWdlX3VybCArICI/b2Zmc2V0PSVkIiAlIG9mZnNldHMubmV4dF9vZmZz'
'ZXQsIF8oIk5leHQiKSwgcmVsPSJuZXh0IikpCiAgICAgICAgcmV0dXJuIGxpbmtzCgogICAgZGVm'
'IGhpZGRlbl9jYXRlZ29yaWVzKHNlbGYpOgogICAgICAgIGhpZGRlbiA9IHsiZm9ybWF0cyIsICJp'
'ZGVudGlmaWVycyIsIENBTElCUkVfQ09MVU1OX0VYVF9MSU5LfQogICAgICAgIGlmIG5vdCBDT05G'
'LmdldCgiRU5BQkxFX0ZPTERFUl9CUk9XU0UiLCBGYWxzZSk6CiAgICAgICAgICAgIGhpZGRlbi5h'
'ZGQoQ0FMSUJSRV9DT0xVTU5fRk9MREVSKQogICAgICAgIGlmIG5vdCBDT05GLmdldCgiRU5BQkxF'
'X1BIWVNJQ0FMX0JPT0tTIiwgVHJ1ZSk6CiAgICAgICAgICAgIGhpZGRlbi5hZGQoQ0FMSUJSRV9D'
'T0xVTU5fTE9DQVRJT04pCiAgICAgICAgcmV0dXJuIGhpZGRlbgoKICAgIGRlZiBwdWJsaWNhdGlv'
'bl9mZWVkKHNlbGYsIGlkcywgb2Zmc2V0LCBwYWdlX3VybCwgdXBfdXJsLCBpZF8sIHNvcnRfYnk9'
'InRpdGxlIiwgYXNjZW5kaW5nPVRydWUsIGZlZWRfdGl0bGU9Tm9uZSk6CiAgICAgICAgIiIi5YWx'
'55So55qE5Zu+5Lmm5YiX6KGoIGZlZWTvvIjlpI3nlKggMS4yIOeahOafpeivoi/ov4fmu6Qv5YiG'
'6aG16YC76L6R77yJ44CCIiIiCiAgICAgICAgaWR4ID0gc2VsZi5jYWxpYnJlX2RiLkZJRUxEX01B'
'UFsiaWQiXQogICAgICAgIGlmIG5vdCBpZHM6CiAgICAgICAgICAgIHJhaXNlIHdlYi5IVFRQRXJy'
'b3IoNDA0LCByZWFzb249Ik5vIGJvb2tzIGZvdW5kIikKICAgICAgICBzb2xlX2lkcyA9IHNlbGYu'
'YWxsX3NvbGVkX2lkcygpCiAgICAgICAgaWRzID0gW2kgZm9yIGkgaW4gaWRzIGlmIGkgbm90IGlu'
'IHNvbGVfaWRzIGFuZCBub3QgYm9va190YWtlZG93bi5pc190YWtlZG93bihpKV0KICAgICAgICBp'
'ZiBub3QgaWRzOgogICAgICAgICAgICByYWlzZSB3ZWIuSFRUUEVycm9yKDQwNCwgcmVhc29uPSJO'
'byBib29rcyBmb3VuZCIpCiAgICAgICAgaXRlbXMgPSBbeCBmb3IgeCBpbiBzZWxmLmNhbGlicmVf'
'ZGIuZGF0YS5pdGVyYWxsKCkgaWYgeFtpZHhdIGluIGlkc10KICAgICAgICBzZWxmLnNvcnQoaXRl'
'bXMsIHNvcnRfYnksIGFzY2VuZGluZykKCiAgICAgICAgbWF4X2l0ZW1zID0gQ09ORlsib3Bkc19t'
'YXhfaXRlbXMiXQogICAgICAgIG9mZnNldHMgPSBPZmZzZXRzKG9mZnNldCwgbWF4X2l0ZW1zLCBs'
'ZW4oaXRlbXMpKQogICAgICAgIGl0ZW1zID0gaXRlbXNbb2Zmc2V0cy5vZmZzZXQ6IG9mZnNldHMu'
'b2Zmc2V0ICsgbWF4X2l0ZW1zXQoKICAgICAgICB1cGRhdGVkID0gc2VsZi5jYWxpYnJlX2RiLmxh'
'c3RfbW9kaWZpZWQoKQogICAgICAgIGZlZWQgPSBzZWxmLmJhc2VfZmVlZChmZWVkX3RpdGxlIG9y'
'IGRlZmF1bHRfZmVlZF90aXRsZSgpLCBpZF8sIHVwZGF0ZWQpCiAgICAgICAgZmVlZFsibGlua3Mi'
'XSA9IHNlbGYucGFnaW5hdGlvbl9saW5rcyhwYWdlX3VybCwgb2Zmc2V0cywgdXBfdXJsKQogICAg'
'ICAgIGZlZWRbInB1YmxpY2F0aW9ucyJdID0gWwogICAgICAgICAgICBwdWJsaWNhdGlvbih4LCBz'
'ZWxmLmNhbGlicmVfZGIsIHVwZGF0ZWQsIENPTkZbIm9wZHNfdXJsX3ByZWZpeCJdKSBmb3IgeCBp'
'biBpdGVtcwogICAgICAgIF0KICAgICAgICByZXR1cm4gc2VsZi53cml0ZV9mZWVkKGZlZWQsIHVw'
'ZGF0ZWQpCgogICAgZGVmIHJvb3RfZmVlZChzZWxmKToKICAgICAgICBjYXRlZ29yaWVzID0gc2Vs'
'Zi5jYWxpYnJlX2RiLmdldF9jYXRlZ29yaWVzKCkKICAgICAgICBjYXRlZ29yeV9tZXRhID0gc2Vs'
'Zi5jYWxpYnJlX2RiLmZpZWxkX21ldGFkYXRhCiAgICAgICAgaGlkZGVuID0gc2VsZi5oaWRkZW5f'
'Y2F0ZWdvcmllcygpCiAgICAgICAgdXBkYXRlZCA9IHNlbGYuY2FsaWJyZV9kYi5sYXN0X21vZGlm'
'aWVkKCkKCiAgICAgICAgZmVlZCA9IHNlbGYuYmFzZV9mZWVkKGRlZmF1bHRfZmVlZF90aXRsZSgp'
'LCAidXJuOm15Ym9va3M6b3BkczI6cm9vdCIsIHVwZGF0ZWQpCiAgICAgICAgZmVlZFsibGlua3Mi'
'XSA9IFsKICAgICAgICAgICAgbmF2X2xpbmsoQkFTRSwgXygiU3RhcnQiKSwgcmVsPSJzdGFydCIp'
'LAogICAgICAgICAgICBuYXZfbGluayhCQVNFLCBfKCJTZWxmIiksIHJlbD0ic2VsZiIpLAogICAg'
'ICAgICAgICB7CiAgICAgICAgICAgICAgICAicmVsIjogInNlYXJjaCIsCiAgICAgICAgICAgICAg'
'ICAiaHJlZiI6IEJBU0UgKyAiL3NlYXJjaC97c2VhcmNoVGVybXN9IiwKICAgICAgICAgICAgICAg'
'ICJ0eXBlIjogT1BEUzJfVFlQRSwKICAgICAgICAgICAgICAgICJ0ZW1wbGF0ZWQiOiBUcnVlLAog'
'ICAgICAgICAgICAgICAgInRpdGxlIjogXygiU2VhcmNoIiksCiAgICAgICAgICAgIH0sCiAgICAg'
'ICAgICAgIG5hdl9saW5rKENPTkZbIm9wZHNfdXJsX3ByZWZpeCJdICsgIi9saWJyYXJ5IiwgIk15'
'UmVhZGVyIiwgcmVsPSJhbHRlcm5hdGUiLCB0eXBlXz0idGV4dC9odG1sIiksCiAgICAgICAgXQoK'
'ICAgICAgICBuYXZpZ2F0aW9uID0gWwogICAgICAgICAgICBuYXZfbGluayhCQVNFICsgIi9uYXYv'
'IiArIGhleGxpZnkoIk9uZXdlc3QiKSwgXygiTmV3ZXN0IikpLAogICAgICAgICAgICBuYXZfbGlu'
'ayhCQVNFICsgIi9uYXYvIiArIGhleGxpZnkoIk90aXRsZSIpLCBfKCJUaXRsZSIpKSwKICAgICAg'
'ICBdCiAgICAgICAgZm9yIGNhdGVnb3J5IGluIHNvcnRlZChjYXRlZ29yaWVzLCBrZXk9bGFtYmRh'
'IGM6IGNhdGVnb3J5X21ldGEuZ2V0KGMsIHt9KS5nZXQoIm5hbWUiLCBjKS5sb3dlcigpKToKICAg'
'ICAgICAgICAgaWYgbm90IGNhdGVnb3JpZXNbY2F0ZWdvcnldIG9yIGNhdGVnb3J5IGluIGhpZGRl'
'bjoKICAgICAgICAgICAgICAgIGNvbnRpbnVlCiAgICAgICAgICAgIG1ldGEgPSBjYXRlZ29yeV9t'
'ZXRhLmdldChjYXRlZ29yeSwgTm9uZSkKICAgICAgICAgICAgaWYgbWV0YSBpcyBOb25lOgogICAg'
'ICAgICAgICAgICAgY29udGludWUKICAgICAgICAgICAgaWYgY2F0ZWdvcnlfbWV0YS5pc19pZ25v'
'cmFibGVfZmllbGQoY2F0ZWdvcnkpIGFuZCBjYXRlZ29yeSBub3QgaW4gY3VzdG9tX2ZpZWxkc190'
'b19kaXNwbGF5KHNlbGYuY2FsaWJyZV9kYik6CiAgICAgICAgICAgICAgICBjb250aW51ZQogICAg'
'ICAgICAgICB0aXRsZSA9IF8oY2F0ZWdvcnlfZGlzcGxheV9uYW1lKGNhdGVnb3J5LCBtZXRhKSkK'
'ICAgICAgICAgICAgbmF2aWdhdGlvbi5hcHBlbmQoCiAgICAgICAgICAgICAgICBuYXZfbGluayhC'
'QVNFICsgIi9uYXYvIiArIGhleGxpZnkoIk4iICsgY2F0ZWdvcnkpLCBfKCJCeSB7MH0iKS5mb3Jt'
'YXQodGl0bGUpKQogICAgICAgICAgICApCiAgICAgICAgZmVlZFsibmF2aWdhdGlvbiJdID0gbmF2'
'aWdhdGlvbgoKICAgICAgICAjIOmmlumhteebtOaOpeW4puS4gOmhteacgOaWsOS5pu+8jFJlYWRl'
'c3Qg562J5a6i5oi356uv5LiA6L+b5p2l5bCx5pyJ5YaF5a655Y+v5rWB5byP6ZiF6K+7CiAgICAg'
'ICAgaWR4ID0gc2VsZi5jYWxpYnJlX2RiLkZJRUxEX01BUFsiaWQiXQogICAgICAgIHNvbGVfaWRz'
'ID0gc2VsZi5hbGxfc29sZWRfaWRzKCkKICAgICAgICBpZHMgPSBbaSBmb3IgaSBpbiBzZWxmLmNh'
'bGlicmVfZGJfY2FjaGUuc2VhcmNoKCIiKQogICAgICAgICAgICAgICBpZiBpIG5vdCBpbiBzb2xl'
'X2lkcyBhbmQgbm90IGJvb2tfdGFrZWRvd24uaXNfdGFrZWRvd24oaSldCiAgICAgICAgaXRlbXMg'
'PSBbeCBmb3IgeCBpbiBzZWxmLmNhbGlicmVfZGIuZGF0YS5pdGVyYWxsKCkgaWYgeFtpZHhdIGlu'
'IGlkc10KICAgICAgICBzZWxmLnNvcnQoaXRlbXMsICJ0aW1lc3RhbXAiLCBGYWxzZSkKICAgICAg'
'ICBpdGVtcyA9IGl0ZW1zWzpDT05GWyJvcGRzX21heF9pdGVtcyJdXQogICAgICAgIGZlZWRbInB1'
'YmxpY2F0aW9ucyJdID0gWwogICAgICAgICAgICBwdWJsaWNhdGlvbih4LCBzZWxmLmNhbGlicmVf'
'ZGIsIHVwZGF0ZWQsIENPTkZbIm9wZHNfdXJsX3ByZWZpeCJdKSBmb3IgeCBpbiBpdGVtcwogICAg'
'ICAgIF0KICAgICAgICByZXR1cm4gc2VsZi53cml0ZV9mZWVkKGZlZWQsIHVwZGF0ZWQpCgogICAg'
'ZGVmIG5hdl9mZWVkKHNlbGYsIHdoaWNoLCBvZmZzZXQ9MCk6CiAgICAgICAgcGFnZV91cmwgPSB1'
'cmxfZm9yKCJuYXYiLCB3aGljaD13aGljaCkKICAgICAgICB1cF91cmwgPSBCQVNFCiAgICAgICAg'
'd2hpY2ggPSB1bmhleGxpZnkod2hpY2gpCiAgICAgICAgdHlwZV8sIHdoaWNoID0gd2hpY2hbMF0s'
'IHdoaWNoWzE6XQogICAgICAgIGlmIHR5cGVfID09ICJPIjoKICAgICAgICAgICAgc29ydCA9ICJ0'
'aW1lc3RhbXAiIGlmIHdoaWNoID09ICJuZXdlc3QiIGVsc2UgInRpdGxlIgogICAgICAgICAgICBh'
'c2NlbmRpbmcgPSB3aGljaCA9PSAidGl0bGUiCiAgICAgICAgICAgIHRpdGxlID0geyJuZXdlc3Qi'
'OiBfKCJOZXdlc3QiKSwgInRpdGxlIjogXygiVGl0bGUiKX0uZ2V0KHdoaWNoLCB3aGljaCkKICAg'
'ICAgICAgICAgcmV0dXJuIHNlbGYucHVibGljYXRpb25fZmVlZCgKICAgICAgICAgICAgICAgIGxp'
'c3Qoc2VsZi5jYWxpYnJlX2RiX2NhY2hlLnNlYXJjaCgiIikpLCBvZmZzZXQsIHBhZ2VfdXJsLCB1'
'cF91cmwsCiAgICAgICAgICAgICAgICAidXJuOm15Ym9va3M6b3BkczI6YWxsOiIgKyBzb3J0LCBz'
'b3J0X2J5PXNvcnQsIGFzY2VuZGluZz1hc2NlbmRpbmcsCiAgICAgICAgICAgICAgICBmZWVkX3Rp'
'dGxlPWRlZmF1bHRfZmVlZF90aXRsZSgpICsgIiA6OiAiICsgXygiQnkgezB9IikuZm9ybWF0KHRp'
'dGxlKSwKICAgICAgICAgICAgKQogICAgICAgIGlmIHR5cGVfID09ICJOIjoKICAgICAgICAgICAg'
'cmV0dXJuIHNlbGYuY2F0ZWdvcnlfZmVlZCh3aGljaCwgcGFnZV91cmwsIHVwX3VybCwgb2Zmc2V0'
'KQogICAgICAgIHJhaXNlIHdlYi5IVFRQRXJyb3IoNDA0LCByZWFzb249Ik5vdCBmb3VuZCIpCgog'
'ICAgZGVmIGNhdGVnb3J5X2ZlZWQoc2VsZiwgY2F0ZWdvcnksIHBhZ2VfdXJsLCB1cF91cmwsIG9m'
'ZnNldD0wKToKICAgICAgICBjYXRlZ29yaWVzID0gc2VsZi5jYWxpYnJlX2RiLmdldF9jYXRlZ29y'
'aWVzKCkKICAgICAgICBpZiBjYXRlZ29yeSBub3QgaW4gY2F0ZWdvcmllczoKICAgICAgICAgICAg'
'cmFpc2Ugd2ViLkhUVFBFcnJvcig0MDQsIHJlYXNvbj0iQ2F0ZWdvcnkgJXIgbm90IGZvdW5kIiAl'
'IGNhdGVnb3J5KQogICAgICAgIGl0ZW1zID0gY2F0ZWdvcmllc1tjYXRlZ29yeV0KICAgICAgICB1'
'cGRhdGVkID0gc2VsZi5jYWxpYnJlX2RiLmxhc3RfbW9kaWZpZWQoKQogICAgICAgIGNhdGVnb3J5'
'X21ldGEgPSBzZWxmLmNhbGlicmVfZGIuZmllbGRfbWV0YWRhdGEKICAgICAgICB0aXRsZSA9IF8o'
'IkJ5IHswfSIpLmZvcm1hdChfKGNhdGVnb3J5X2Rpc3BsYXlfbmFtZShjYXRlZ29yeSwgY2F0ZWdv'
'cnlfbWV0YS5nZXQoY2F0ZWdvcnksIHt9KSkpKQoKICAgICAgICBNQVhfSVRFTVMgPSBDT05GWyJv'
'cGRzX21heF91bmdyb3VwZWRfaXRlbXMiXQogICAgICAgIGZlZWQgPSBzZWxmLmJhc2VfZmVlZChk'
'ZWZhdWx0X2ZlZWRfdGl0bGUoKSArICIgOjogIiArIHRpdGxlLCAidXJuOm15Ym9va3M6b3BkczI6'
'Y2F0OiIgKyBjYXRlZ29yeSwgdXBkYXRlZCkKICAgICAgICBmZWVkWyJsaW5rcyJdID0gc2VsZi5w'
'YWdpbmF0aW9uX2xpbmtzKHBhZ2VfdXJsLCBPZmZzZXRzKG9mZnNldCwgQ09ORlsib3Bkc19tYXhf'
'aXRlbXMiXSwgbGVuKGl0ZW1zKSksIHVwX3VybCkKCiAgICAgICAgaWYgbGVuKGl0ZW1zKSA8PSBN'
'QVhfSVRFTVM6CiAgICAgICAgICAgIG9mZnNldHMgPSBPZmZzZXRzKG9mZnNldCwgQ09ORlsib3Bk'
'c19tYXhfaXRlbXMiXSwgbGVuKGl0ZW1zKSkKICAgICAgICAgICAgcGFnZSA9IGxpc3QoaXRlbXMp'
'W29mZnNldHMub2Zmc2V0OiBvZmZzZXRzLm9mZnNldCArIENPTkZbIm9wZHNfbWF4X2l0ZW1zIl1d'
'CiAgICAgICAgICAgIGZlZWRbIm5hdmlnYXRpb24iXSA9IFsKICAgICAgICAgICAgICAgIG5hdl9s'
'aW5rKAogICAgICAgICAgICAgICAgICAgIEJBU0UgKyAiL2NhdGVnb3J5LyIgKyBoZXhsaWZ5KGNh'
'dGVnb3J5KSArICIvIiArIGhleGxpZnkoCiAgICAgICAgICAgICAgICAgICAgICAgICgiSSIgKyBz'
'dHIoaXRlbS5pZCkgKyAiOiIgKyBpdGVtLmNhdGVnb3J5KSBpZiBpdGVtLmlkIGlzIG5vdCBOb25l'
'IGVsc2UgKCJOIiArIGl0ZW0ubmFtZSkKICAgICAgICAgICAgICAgICAgICApLAogICAgICAgICAg'
'ICAgICAgICAgIGl0ZW0uc29ydCBpZiBpdGVtLnVzZV9zb3J0X2FzX25hbWUgZWxzZSBpdGVtLm5h'
'bWUsCiAgICAgICAgICAgICAgICApCiAgICAgICAgICAgICAgICBmb3IgaXRlbSBpbiBwYWdlCiAg'
'ICAgICAgICAgIF0KICAgICAgICBlbHNlOgogICAgICAgICAgICBncm91cHMgPSB7fQogICAgICAg'
'ICAgICBmb3IgeCBpbiBpdGVtczoKICAgICAgICAgICAgICAgIGMgPSBmaXJzdF9jaGFyKHgpLnVw'
'cGVyKCkKICAgICAgICAgICAgICAgIGdyb3Vwc1tjXSA9IGdyb3Vwcy5nZXQoYywgMCkgKyAxCiAg'
'ICAgICAgICAgIG9mZnNldHMgPSBPZmZzZXRzKG9mZnNldCwgQ09ORlsib3Bkc19tYXhfaXRlbXMi'
'XSwgbGVuKGdyb3VwcykpCiAgICAgICAgICAgIHBhZ2UgPSBzb3J0ZWQoZ3JvdXBzKVtvZmZzZXRz'
'Lm9mZnNldDogb2Zmc2V0cy5vZmZzZXQgKyBDT05GWyJvcGRzX21heF9pdGVtcyJdXQogICAgICAg'
'ICAgICBmZWVkWyJuYXZpZ2F0aW9uIl0gPSBbCiAgICAgICAgICAgICAgICBuYXZfbGluayhCQVNF'
'ICsgIi9jYXRlZ29yeWdyb3VwLyIgKyBoZXhsaWZ5KGNhdGVnb3J5KSArICIvIiArIGhleGxpZnko'
'YyksIGMpIGZvciBjIGluIHBhZ2UKICAgICAgICAgICAgXQogICAgICAgIHJldHVybiBzZWxmLndy'
'aXRlX2ZlZWQoZmVlZCwgdXBkYXRlZCkKCiAgICBkZWYgY2F0ZWdvcnlncm91cF9mZWVkKHNlbGYs'
'IGNhdGVnb3J5LCB3aGljaCwgb2Zmc2V0PTApOgogICAgICAgIGNhdGVnb3JpZXMgPSBzZWxmLmNh'
'bGlicmVfZGIuZ2V0X2NhdGVnb3JpZXMoKQogICAgICAgIGlmIGNhdGVnb3J5IG5vdCBpbiBjYXRl'
'Z29yaWVzOgogICAgICAgICAgICByYWlzZSB3ZWIuSFRUUEVycm9yKDQwNCwgcmVhc29uPSJDYXRl'
'Z29yeSBub3QgZm91bmQiKQogICAgICAgIGl0ZW1zID0gW3ggZm9yIHggaW4gY2F0ZWdvcmllc1tj'
'YXRlZ29yeV0gaWYgZmlyc3RfY2hhcih4KS5sb3dlcigpID09IHdoaWNoLmxvd2VyKCldCiAgICAg'
'ICAgaWYgbm90IGl0ZW1zOgogICAgICAgICAgICByYWlzZSB3ZWIuSFRUUEVycm9yKDQwNCwgcmVh'
'c29uPSJObyBpdGVtcyBpbiBncm91cCIpCiAgICAgICAgcGFnZV91cmwgPSB1cmxfZm9yKCJjYXRl'
'Z29yeWdyb3VwIiwgY2F0ZWdvcnk9aGV4bGlmeShjYXRlZ29yeSksIHdoaWNoPWhleGxpZnkod2hp'
'Y2gpKQogICAgICAgIHVwX3VybCA9IHVybF9mb3IoIm5hdiIsIHdoaWNoPWhleGxpZnkoIk4iICsg'
'Y2F0ZWdvcnkpKQogICAgICAgIHVwZGF0ZWQgPSBzZWxmLmNhbGlicmVfZGIubGFzdF9tb2RpZmll'
'ZCgpCiAgICAgICAgb2Zmc2V0cyA9IE9mZnNldHMob2Zmc2V0LCBDT05GWyJvcGRzX21heF9pdGVt'
'cyJdLCBsZW4oaXRlbXMpKQogICAgICAgIHBhZ2UgPSBsaXN0KGl0ZW1zKVtvZmZzZXRzLm9mZnNl'
'dDogb2Zmc2V0cy5vZmZzZXQgKyBDT05GWyJvcGRzX21heF9pdGVtcyJdXQogICAgICAgIGZlZWQg'
'PSBzZWxmLmJhc2VfZmVlZCgKICAgICAgICAgICAgZGVmYXVsdF9mZWVkX3RpdGxlKCkgKyAiIDo6'
'ICIgKyBjYXRlZ29yeSArICIgOjogIiArIHdoaWNoLAogICAgICAgICAgICAidXJuOm15Ym9va3M6'
'b3BkczI6Z3JvdXA6IiArIGNhdGVnb3J5ICsgIjoiICsgd2hpY2gsIHVwZGF0ZWQsCiAgICAgICAg'
'KQogICAgICAgIGZlZWRbImxpbmtzIl0gPSBzZWxmLnBhZ2luYXRpb25fbGlua3MocGFnZV91cmws'
'IG9mZnNldHMsIHVwX3VybCkKICAgICAgICBmZWVkWyJuYXZpZ2F0aW9uIl0gPSBbCiAgICAgICAg'
'ICAgIG5hdl9saW5rKAogICAgICAgICAgICAgICAgQkFTRSArICIvY2F0ZWdvcnkvIiArIGhleGxp'
'ZnkoY2F0ZWdvcnkpICsgIi8iICsgaGV4bGlmeSgKICAgICAgICAgICAgICAgICAgICAoIkkiICsg'
'c3RyKGl0ZW0uaWQpICsgIjoiICsgaXRlbS5jYXRlZ29yeSkgaWYgaXRlbS5pZCBpcyBub3QgTm9u'
'ZSBlbHNlICgiTiIgKyBpdGVtLm5hbWUpCiAgICAgICAgICAgICAgICApLAogICAgICAgICAgICAg'
'ICAgaXRlbS5zb3J0IGlmIGl0ZW0udXNlX3NvcnRfYXNfbmFtZSBlbHNlIGl0ZW0ubmFtZSwKICAg'
'ICAgICAgICAgKQogICAgICAgICAgICBmb3IgaXRlbSBpbiBwYWdlCiAgICAgICAgXQogICAgICAg'
'IHJldHVybiBzZWxmLndyaXRlX2ZlZWQoZmVlZCwgdXBkYXRlZCkKCiAgICBkZWYgY2F0ZWdvcnlf'
'Ym9va3Moc2VsZiwgY2F0ZWdvcnksIHZhbHVlLCBvZmZzZXQ9MCk6CiAgICAgICAgY2F0ZWdvcmll'
'cyA9IHNlbGYuY2FsaWJyZV9kYi5nZXRfY2F0ZWdvcmllcygpCiAgICAgICAgaWYgY2F0ZWdvcnkg'
'bm90IGluIGNhdGVnb3JpZXM6CiAgICAgICAgICAgIHJhaXNlIHdlYi5IVFRQRXJyb3IoNDA0LCBy'
'ZWFzb249IkNhdGVnb3J5IG5vdCBmb3VuZCIpCiAgICAgICAgcGFnZV91cmwgPSB1cmxfZm9yKAog'
'ICAgICAgICAgICAiY2F0ZWdvcnkiLCBjYXRlZ29yeT1oZXhsaWZ5KGNhdGVnb3J5KSwgd2hpY2g9'
'aGV4bGlmeSgiSSIgKyBzdHIodmFsdWUpICsgIjoiICsgY2F0ZWdvcnkpCiAgICAgICAgKQogICAg'
'ICAgIHVwX3VybCA9IHVybF9mb3IoIm5hdiIsIHdoaWNoPWhleGxpZnkoIk4iICsgY2F0ZWdvcnkp'
'KQogICAgICAgIHEgPSAidGFncyIgaWYgY2F0ZWdvcnkgPT0gIm5ld3MiIGVsc2UgY2F0ZWdvcnkK'
'ICAgICAgICBpZHMgPSBzZWxmLmNhbGlicmVfZGIuZ2V0X2Jvb2tzX2Zvcl9jYXRlZ29yeShxLCB2'
'YWx1ZSkKICAgICAgICByZXR1cm4gc2VsZi5wdWJsaWNhdGlvbl9mZWVkKAogICAgICAgICAgICBp'
'ZHMsIG9mZnNldCwgcGFnZV91cmwsIHVwX3VybCwgInVybjpteWJvb2tzOm9wZHMyOmNhdDoiICsg'
'Y2F0ZWdvcnkgKyAiOiIgKyBzdHIodmFsdWUpLAogICAgICAgICAgICBzb3J0X2J5PSJzZXJpZXMi'
'IGlmIGNhdGVnb3J5ID09ICJzZXJpZXMiIGVsc2UgInRpdGxlIiwKICAgICAgICApCgogICAgZGVm'
'IHNlYXJjaF9mZWVkKHNlbGYsIHF1ZXJ5LCBvZmZzZXQ9MCk6CiAgICAgICAgcGFnZV91cmwgPSB1'
'cmxfZm9yKCJzZWFyY2giLCBxdWVyeT1xdWVyeSkKICAgICAgICB0cnk6CiAgICAgICAgICAgIGlk'
'cyA9IHNlbGYuc2VhcmNoX2Zvcl9ib29rcyhxdWVyeSkKICAgICAgICBleGNlcHQgRXhjZXB0aW9u'
'OgogICAgICAgICAgICByYWlzZSB3ZWIuSFRUUEVycm9yKDQwNCwgcmVhc29uPSJTZWFyY2g6ICVy'
'IG5vdCB1bmRlcnN0b29kIiAlIHF1ZXJ5KQogICAgICAgIHJldHVybiBzZWxmLnB1YmxpY2F0aW9u'
'X2ZlZWQoCiAgICAgICAgICAgIGlkcywgb2Zmc2V0LCBwYWdlX3VybCwgQkFTRSwgInVybjpteWJv'
'b2tzOm9wZHMyOnNlYXJjaDoiICsgcXVlcnksCiAgICAgICAgICAgIGZlZWRfdGl0bGU9ZGVmYXVs'
'dF9mZWVkX3RpdGxlKCkgKyAiIDo6ICIgKyBfKCJTZWFyY2giKSArICI6ICIgKyBxdWVyeSwKICAg'
'ICAgICApCgoKY2xhc3MgT3BkczJJbmRleChPcGRzMkhhbmRsZXIpOgogICAgZGVmIGdldChzZWxm'
'KToKICAgICAgICBzZWxmLmNoZWNrX29wZHNfZW5hYmxlZCgpCiAgICAgICAgcmV0dXJuIHNlbGYu'
'cm9vdF9mZWVkKCkKCgpjbGFzcyBPcGRzMk5hdihPcGRzMkhhbmRsZXIpOgogICAgZGVmIGdldChz'
'ZWxmLCB3aGljaCk6CiAgICAgICAgc2VsZi5jaGVja19vcGRzX2VuYWJsZWQoKQogICAgICAgIHJl'
'dHVybiBzZWxmLm5hdl9mZWVkKHdoaWNoLCBvZmZzZXQ9c2VsZi5nZXRfYXJndW1lbnQoIm9mZnNl'
'dCIsIDApKQoKCmNsYXNzIE9wZHMyQ2F0ZWdvcnkoT3BkczJIYW5kbGVyKToKICAgIGRlZiBnZXQo'
'c2VsZiwgY2F0ZWdvcnksIHdoaWNoKToKICAgICAgICBzZWxmLmNoZWNrX29wZHNfZW5hYmxlZCgp'
'CiAgICAgICAgY2F0ZWdvcnksIHdoaWNoID0gdW5oZXhsaWZ5KGNhdGVnb3J5KSwgdW5oZXhsaWZ5'
'KHdoaWNoKQogICAgICAgICMg5YiG57G75p2h55uu6ZO+5o6l5b2i5aaCIC9vcGRzMi9jYXRlZ29y'
'eS88aGV4KGNhdGVnb3J5KT4vPGhleCgiSTxpZD46PGNhdGVnb3J5PiIpPgogICAgICAgICMg5LiO'
'IDEuMiDnmoQgb3Bkc19jYXRlZ29yeSDlr7npvZDvvJrlj6rmjqXlj5fmjIkgaWQg55qE5YiG57G7'
'6aG577yM5aSN5ZCI5YiX5oyJIGxvb2t1cCBrZXkg5aSE55CG44CCCiAgICAgICAgaWYgd2hpY2gu'
'c3RhcnRzd2l0aCgiSSIpOgogICAgICAgICAgICByZXN0ID0gd2hpY2hbMTpdCiAgICAgICAgICAg'
'IHAgPSByZXN0LmZpbmQoIjoiKQogICAgICAgICAgICB2YWx1ZSA9IHJlc3RbOnBdIGlmIHAgPj0g'
'MCBlbHNlIHJlc3QKICAgICAgICAgICAgY2F0ID0gcmVzdFtwICsgMTpdIGlmIHAgPj0gMCBlbHNl'
'IGNhdGVnb3J5CiAgICAgICAgICAgIGlmIHAgPj0gMCBhbmQgbm90IGNhdDoKICAgICAgICAgICAg'
'ICAgIHJhaXNlIHdlYi5IVFRQRXJyb3IoNDA0LCByZWFzb249IkNhdGVnb3J5IG5vdCBmb3VuZCIp'
'CiAgICAgICAgICAgIHRyeToKICAgICAgICAgICAgICAgIHZhbHVlID0gaW50KHZhbHVlWzp2YWx1'
'ZS5maW5kKCI6IildKSBpZiAiOiIgaW4gdmFsdWUgZWxzZSBpbnQodmFsdWUpCiAgICAgICAgICAg'
'IGV4Y2VwdCBWYWx1ZUVycm9yOgogICAgICAgICAgICAgICAgcGFzcyAgIyDlpI3lkIjliJfvvJrk'
'v53nlZnlrZfnrKbkuLIgbG9va3VwIGtleQogICAgICAgICAgICByZXR1cm4gc2VsZi5jYXRlZ29y'
'eV9ib29rcyhjYXQsIHZhbHVlLCBzZWxmLmdldF9hcmd1bWVudCgib2Zmc2V0IiwgMCkpCiAgICAg'
'ICAgcmFpc2Ugd2ViLkhUVFBFcnJvcig0MDQsIHJlYXNvbj0iTm9uIGlkIGNhdGVnb3JpZXMgbm90'
'IHN1cHBvcnRlZCIpCgoKY2xhc3MgT3BkczJDYXRlZ29yeUdyb3VwKE9wZHMySGFuZGxlcik6CiAg'
'ICBkZWYgZ2V0KHNlbGYsIGNhdGVnb3J5LCB3aGljaCk6CiAgICAgICAgc2VsZi5jaGVja19vcGRz'
'X2VuYWJsZWQoKQogICAgICAgIHJldHVybiBzZWxmLmNhdGVnb3J5Z3JvdXBfZmVlZCh1bmhleGxp'
'ZnkoY2F0ZWdvcnkpLCB1bmhleGxpZnkod2hpY2gpLCBzZWxmLmdldF9hcmd1bWVudCgib2Zmc2V0'
'IiwgMCkpCgoKY2xhc3MgT3BkczJTZWFyY2goT3BkczJIYW5kbGVyKToKICAgIGRlZiBnZXQoc2Vs'
'Ziwgd2hpY2g9Tm9uZSk6CiAgICAgICAgc2VsZi5jaGVja19vcGRzX2VuYWJsZWQoKQogICAgICAg'
'IHF1ZXJ5ID0gd2hpY2ggb3Igc2VsZi5nZXRfYXJndW1lbnQoInEiLCAiIikgb3Igc2VsZi5nZXRf'
'YXJndW1lbnQoInF1ZXJ5IiwgIiIpCiAgICAgICAgaWYgbm90IHF1ZXJ5OgogICAgICAgICAgICBy'
'YWlzZSB3ZWIuSFRUUEVycm9yKDQwMCwgcmVhc29uPSJNaXNzaW5nIHNlYXJjaCBxdWVyeSIpCiAg'
'ICAgICAgcmV0dXJuIHNlbGYuc2VhcmNoX2ZlZWQocXVlcnksIG9mZnNldD1zZWxmLmdldF9hcmd1'
'bWVudCgib2Zmc2V0IiwgMCkpCgoKZGVmIHJvdXRlcygpOgogICAgcmV0dXJuIFsKICAgICAgICAo'
'ciIvb3BkczIvPyIsIE9wZHMySW5kZXgpLAogICAgICAgIChyIi9vcGRzMi9zZWFyY2gvPyIsIE9w'
'ZHMyU2VhcmNoKSwKICAgICAgICAociIvb3BkczIvc2VhcmNoLyguKikiLCBPcGRzMlNlYXJjaCks'
'CiAgICAgICAgKHIiL29wZHMyL25hdi8oLiopIiwgT3BkczJOYXYpLAogICAgICAgIChyIi9vcGRz'
'Mi9jYXRlZ29yeS8oLiopLyguKikiLCBPcGRzMkNhdGVnb3J5KSwKICAgICAgICAociIvb3BkczIv'
'Y2F0ZWdvcnlncm91cC8oLiopLyguKikiLCBPcGRzMkNhdGVnb3J5R3JvdXApLAogICAgXQo='
OPDS2_B64_EOF
cat > "$TMP/init.py" <<'INIT_B64_EOF'
'IyEvdXNyL2Jpbi9weXRob24KIyAtKi0gY29kaW5nOiBVVEYtOCAtKi0KCgpkZWYgcm91dGVzKCk6'
'CiAgICBmcm9tIC4gaW1wb3J0IGJvb2sKICAgIGZyb20gLiBpbXBvcnQgdXNlcgogICAgZnJvbSAu'
'IGltcG9ydCBtZXRhCiAgICBmcm9tIC4gaW1wb3J0IHN0YXRpY19maWxlcwogICAgZnJvbSAuIGlt'
'cG9ydCBvcGRzCiAgICBmcm9tIC4gaW1wb3J0IG9wZHMyICAgICAgICAgICMgW09QRFMyXSDmlrDl'
'op7vvJpPUERTIDIuMCAoYXBwbGljYXRpb24vb3Bkcytqc29uKSDmnI3liqHnq68KICAgIGZyb20g'
'LiBpbXBvcnQgYWRtaW4KICAgIGZyb20gLiBpbXBvcnQgc2NhbgogICAgZnJvbSAuIGltcG9ydCBh'
'c3Npc3RhbnQKICAgIGZyb20gLiBpbXBvcnQgYXVkaW8KICAgIGZyb20gLiBpbXBvcnQgbWNwCiAg'
'ICBmcm9tIC4gaW1wb3J0IGJhcmNvZGUKICAgIGZyb20gLiBpbXBvcnQgdG9vbGJveAogICAgZnJv'
'bSAuIGltcG9ydCB0dHMKICAgIGZyb20gLiBpbXBvcnQga29yZWFkZXIKICAgIGZyb20gLiBpbXBv'
'cnQgdmVyc2lvbgogICAgZnJvbSAuIGltcG9ydCB0YWtlZG93bgoKICAgIHJvdXRlcyA9IFtdCiAg'
'ICByb3V0ZXMgKz0gYXNzaXN0YW50LnJvdXRlcygpCiAgICByb3V0ZXMgKz0gbWNwLnJvdXRlcygp'
'CiAgICByb3V0ZXMgKz0gYWRtaW4ucm91dGVzKCkKICAgIHJvdXRlcyArPSBiYXJjb2RlLnJvdXRl'
'cygpCiAgICByb3V0ZXMgKz0gc2Nhbi5yb3V0ZXMoKQogICAgcm91dGVzICs9IG9wZHMucm91dGVz'
'KCkKICAgIHJvdXRlcyArPSBvcGRzMi5yb3V0ZXMoKSAgICAgICMgW09QRFMyXSDmlrDlop7vvJvk'
'uI4gMS4yIOeahCAvb3BkcyDlubblrZjvvIzkupLkuI3lubLmibAKICAgIHJvdXRlcyArPSBib29r'
'LnJvdXRlcygpCiAgICByb3V0ZXMgKz0gdXNlci5yb3V0ZXMoKQogICAgcm91dGVzICs9IG1ldGEu'
'cm91dGVzKCkKICAgIHJvdXRlcyArPSBhdWRpby5yb3V0ZXMoKQogICAgcm91dGVzICs9IHRvb2xi'
'b3gucm91dGVzKCkKICAgIHJvdXRlcyArPSB0dHMucm91dGVzKCkKICAgIHJvdXRlcyArPSBrb3Jl'
'YWRlci5yb3V0ZXMoKQogICAgcm91dGVzICs9IHZlcnNpb24ucm91dGVzKCkKICAgICMg44CM54mI'
'5p2D5LiL5p6244CN566h55CG5o6l5Y+j77yM5b+F6aG75o6S5ZyoIHN0YXRpY19maWxlcyDnmoQg'
'Y2F0Y2gtYWxsIOS5i+WJjQogICAgcm91dGVzICs9IHRha2Vkb3duLnJvdXRlcygpCiAgICByb3V0'
'ZXMgKz0gc3RhdGljX2ZpbGVzLnJvdXRlcygpCiAgICByZXR1cm4gcm91dGVzCg=='
INIT_B64_EOF
base64 -d "$TMP/opds2.py"  > "$TMP/opds2.real.py" || die "opds2.py 解码失败"
base64 -d "$TMP/init.py"   > "$TMP/init.real.py"  || die "__init__.py 解码失败"
mv "$TMP/opds2.real.py" "$TMP/opds2.py"
mv "$TMP/init.real.py"  "$TMP/init.py"
[ -s "$TMP/opds2.py" ] || die "释放出的 opds2.py 为空"
python3 -c "import ast,sys; ast.parse(open(sys.argv[1],encoding='utf-8').read()); ast.parse(open(sys.argv[2],encoding='utf-8').read())" \
  "$TMP/opds2.py" "$TMP/init.py" || die "内嵌源码语法自检失败"
ok "两个文件已释放并通过本机语法检查"

step "2/6 备份原文件"
docker exec "$CONTAINER" sh -c "
  if [ -f '$HANDLERS/__init__.py.bak-opds2' ]; then
    echo '  备份已存在，保留首次安装前的版本'
  else
    cp '$HANDLERS/__init__.py' '$HANDLERS/__init__.py.bak-opds2' && echo '  已备份 __init__.py -> __init__.py.bak-opds2'
  fi
"
docker exec "$CONTAINER" sh -c "[ -f '$HANDLERS/__init__.py.bak-opds2' ]" || die "备份失败，中止"

step "3/6 拷贝文件进容器"
docker cp "$TMP/opds2.py" "$CONTAINER:$HANDLERS/opds2.py"
docker cp "$TMP/init.py"  "$CONTAINER:$HANDLERS/__init__.py"
docker exec "$CONTAINER" sh -c "chmod 644 '$HANDLERS/opds2.py' '$HANDLERS/__init__.py'"
ok "已写入 opds2.py 与 __init__.py"

step "4/6 容器内语法预检（失败自动回滚）"
PYBIN="$(docker exec "$CONTAINER" sh -c 'for c in python3 python; do command -v "$c" >/dev/null 2>&1 && { printf "%s\n" "$c"; break; }; done' 2>/dev/null | head -1 || true)"
if [ -n "$PYBIN" ] && ! docker exec "$CONTAINER" "$PYBIN" -m py_compile "$HANDLERS/opds2.py" "$HANDLERS/__init__.py" 2>/dev/null; then
  warn "语法预检失败，自动回滚"
  docker exec "$CONTAINER" sh -c "cp '$HANDLERS/__init__.py.bak-opds2' '$HANDLERS/__init__.py' && rm -f '$HANDLERS/opds2.py'" || true
  die "安装失败并已回滚，请检查输出"
fi
ok "语法预检通过（${PYBIN:-跳过，本机 AST 已校验}）"

step "5/6 重启 tornado（nginx 不动）"
docker exec "$CONTAINER" supervisorctl restart mybooks:tornado || die "tornado 重启失败；用 --rollback 回滚"

step "6/6 HTTP 验收"
sleep 2
HOST_IP="127.0.0.1"
if command -v curl >/dev/null 2>&1; then
  CODE="$(curl -s -o "$TMP/resp" -w '%{http_code}' --max-time 8 "http://$HOST_IP:$HTTP_PORT/opds2" || true)"
  CT="$(curl -s -D - -o /dev/null --max-time 8 "http://$HOST_IP:$HTTP_PORT/opds2" 2>/dev/null | tr -d '\r' | grep -i '^Content-Type:' | tail -1 || true)"
  if [ "$CODE" = "200" ]; then
    ok "GET /opds2 -> 200  ${CT}"
    grep -q 'opds+json' "$TMP/resp" && ok "响应含 OPDS 2.0 context" || warn "响应里没看到 opds+json context，请手动核对"
  elif [ "$CODE" = "401" ]; then
    ok "GET /opds2 -> 401（站点开启了必须登录，属正常；OPDS 客户端填账号即可）"
  else
    warn "GET /opds2 -> ${CODE:-无响应}；可能端口不对或 tornado 尚未就绪，稍后手动访问 http://<NAS_IP>:$HTTP_PORT/opds2"
  fi
else
  warn "本机没有 curl，跳过自动验收；请手动访问 http://<NAS_IP>:$HTTP_PORT/opds2"
fi

log ""
log "============================================================"
ok "OPDS 2.0 安装完成"
log "  OPDS 2.0 地址 : http://<NAS_IP>:$HTTP_PORT/opds2"
log "  原 OPDS 1.2   : http://<NAS_IP>:$HTTP_PORT/opds  （不受影响）"
log "  客户端        : Readest / foliate / 月读 添加上面 /opds2 地址即可在线流式阅读"
log "  回滚命令      : bash $0 --rollback"
log "  注意          : docker compose up -d --build 重建镜像后会回到镜像版本，需重新跑本脚本"
log "============================================================"
