#!/usr/bin/env bash
# ============================================================================
# 更新 /opds-readme 说明页：同时展示 OPDS 2.0（推荐）与 OPDS 1.2（兼容）
# 自包含脚本：新页面以 base64 内嵌，只需这一个文件即可在 NAS 上运行。
#
#   bash update-opds-readme.sh
#
# 备份原页面到 /var/www/mybooks/app/dist/opds-readme/index.html.bak-<时间戳>
# 不重建镜像、不改 nginx、不重启容器，静态文件即时生效。
# ============================================================================
set -euo pipefail

log()  { printf '%s\n' "$*"; }
ok()   { printf '  [OK] %s\n' "$*"; }
warn() { printf '  [!] %s\n' "$*"; }
die()  { printf '  [X] %s\n' "$*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

command -v docker >/dev/null 2>&1 || die "找不到 docker 命令"

if [ -z "${CONTAINER:-}" ]; then
  CONTAINER="$(docker ps --format '{{.Names}}' | grep -E '^(mybooks|audiobook-mybooks)' | head -1 || true)"
  [ -n "$CONTAINER" ] || die "没找到 mybooks 容器；用 CONTAINER=<容器名> bash $0 指定"
fi
docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null | grep -q true \
  || die "容器 $CONTAINER 没在运行"

PAGE="/var/www/mybooks/app/dist/opds-readme/index.html"
docker exec "$CONTAINER" sh -c "[ -d /var/www/mybooks/app/dist/opds-readme ]" \
  || die "容器内找不到 opds-readme 目录（请确认是 mybooks 镜像）"

step "1/4 备份原说明页"
STAMP="$(date +%Y%m%d-%H%M%S)"
BAK="$PAGE.bak-$STAMP"
docker exec "$CONTAINER" cp "$PAGE" "$BAK"
ok "已备份到 $BAK"

step "2/4 写入新说明页"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/page.b64" <<'B64_EOF'
PCFkb2N0eXBlIGh0bWw+CjxodG1sIGxhbmc9InpoLUNOIj4KPGhlYWQ+CjxtZXRhIGNoYXJzZXQ9
InV0Zi04Ij4KPG1ldGEgbmFtZT0idmlld3BvcnQiIGNvbnRlbnQ9IndpZHRoPWRldmljZS13aWR0
aCxpbml0aWFsLXNjYWxlPTEiPgo8dGl0bGU+T1BEUyDnlLXlrZDkuablupMgwrcgTXlCb29rczwv
dGl0bGU+CjxzdHlsZT4KICA6cm9vdCB7IGNvbG9yLXNjaGVtZTogbGlnaHQgZGFyazsgfQogIGJv
ZHkgeyBtYXJnaW46MDsgZm9udC1mYW1pbHk6LWFwcGxlLXN5c3RlbSxCbGlua01hY1N5c3RlbUZv
bnQsIlNlZ29lIFVJIiwiTWljcm9zb2Z0IFlhSGVpIixzYW5zLXNlcmlmOyBsaW5lLWhlaWdodDox
Ljc7IGNvbG9yOiMyNjMyMzg7IGJhY2tncm91bmQ6I2Y3ZjlmYTsgfQogIC53cmFwIHsgbWF4LXdp
ZHRoOjg2MHB4OyBtYXJnaW46MCBhdXRvOyBwYWRkaW5nOjMycHggMjBweCA2NHB4OyB9CiAgaDEg
eyB0ZXh0LWFsaWduOmNlbnRlcjsgbWFyZ2luOjAgMCA0cHg7IGZvbnQtc2l6ZToyOHB4OyB9CiAg
LnN1YiB7IHRleHQtYWxpZ246Y2VudGVyOyBjb2xvcjojNjA3ZDhiOyBtYXJnaW4tYm90dG9tOjI4
cHg7IGZvbnQtc2l6ZToxNHB4OyB9CiAgLmljb24geyBkaXNwbGF5OmJsb2NrOyBtYXJnaW46MCBh
dXRvIDE4cHg7IHdpZHRoOjcycHg7IH0KICBzZWN0aW9uIHsgYmFja2dyb3VuZDojZmZmOyBib3Jk
ZXItcmFkaXVzOjEwcHg7IHBhZGRpbmc6MjBweCAyNHB4OyBtYXJnaW4tYm90dG9tOjE4cHg7IGJv
eC1zaGFkb3c6MCAxcHggNHB4IHJnYmEoMCwwLDAsLjA2KTsgfQogIGgyIHsgZm9udC1zaXplOjE5
cHg7IG1hcmdpbjowIDAgMTJweDsgYm9yZGVyLWxlZnQ6NHB4IHNvbGlkICMxOTc2RDI7IHBhZGRp
bmctbGVmdDoxMHB4OyB9CiAgaDMgeyBmb250LXNpemU6MTZweDsgbWFyZ2luOjE4cHggMCA4cHg7
IH0KICBjb2RlIHsgYmFja2dyb3VuZDojZWVmMmY1OyBwYWRkaW5nOjNweCA3cHg7IGJvcmRlci1y
YWRpdXM6NHB4OyBmb250LXNpemU6MTRweDsgd29yZC1icmVhazpicmVhay1hbGw7IH0KICAubGlu
ay1yb3cgeyBkaXNwbGF5OmZsZXg7IGFsaWduLWl0ZW1zOmNlbnRlcjsgZ2FwOjEwcHg7IGZsZXgt
d3JhcDp3cmFwOyBtYXJnaW46MTBweCAwOyB9CiAgLmJhZGdlIHsgZGlzcGxheTppbmxpbmUtYmxv
Y2s7IGZvbnQtc2l6ZToxMnB4OyBwYWRkaW5nOjJweCA4cHg7IGJvcmRlci1yYWRpdXM6MTBweDsg
YmFja2dyb3VuZDojZThmNWU5OyBjb2xvcjojMmU3ZDMyOyBtYXJnaW4tbGVmdDo4cHg7IH0KICAu
YmFkZ2Uub2xkIHsgYmFja2dyb3VuZDojZjVmNWY1OyBjb2xvcjojNjE2MTYxOyB9CiAgYnV0dG9u
IHsgYm9yZGVyOjA7IGJhY2tncm91bmQ6IzE5NzZEMjsgY29sb3I6I2ZmZjsgYm9yZGVyLXJhZGl1
czo1cHg7IHBhZGRpbmc6NnB4IDEycHg7IGN1cnNvcjpwb2ludGVyOyBmb250LXNpemU6MTNweDsg
fQogIGJ1dHRvbjpob3ZlciB7IGJhY2tncm91bmQ6IzE1NjVDMDsgfQogIGxpIHsgbWFyZ2luOjZw
eCAwOyB9CiAgLm5vdGUgeyBiYWNrZ3JvdW5kOiNmZmY4ZTE7IGJvcmRlci1sZWZ0OjRweCBzb2xp
ZCAjZmZiMzAwOyB9CiAgQG1lZGlhIChwcmVmZXJzLWNvbG9yLXNjaGVtZTogZGFyaykgewogICAg
Ym9keSB7IGNvbG9yOiNlY2VmZjE7IGJhY2tncm91bmQ6IzEyMTIxMjsgfQogICAgc2VjdGlvbiB7
IGJhY2tncm91bmQ6IzFlMWUxZTsgYm94LXNoYWRvdzpub25lOyB9CiAgICBjb2RlIHsgYmFja2dy
b3VuZDojMmMyYzJjOyB9CiAgICAuYmFkZ2Uub2xkIHsgYmFja2dyb3VuZDojMzMzOyBjb2xvcjoj
YmJiOyB9CiAgfQo8L3N0eWxlPgo8L2hlYWQ+Cjxib2R5Pgo8ZGl2IGNsYXNzPSJ3cmFwIj4KICA8
aW1nIGNsYXNzPSJpY29uIiBzcmM9Ii9pY29ucy9vcGRzLnN2ZyIgYWx0PSJPUERTIj4KICA8aDE+
T1BEUyDnlLXlrZDkuablupM8L2gxPgogIDxkaXYgY2xhc3M9InN1YiI+5Zyo6ZiF6K+75Zmo5Lit
55u05o6l5rWP6KeI44CB5LiL6L295bm25Zyo57q/5rWB5byP6ZiF6K+75Lmm5bqT6YeM55qE5Lmm
PC9kaXY+CgogIDxzZWN0aW9uPgogICAgPGgyPuS5puW6k+WcsOWdgDwvaDI+CiAgICA8aDM+T1BE
UyAyLjDvvIjmjqjojZDvvIzmlK/mjIHlnKjnur/mtYHlvI/pmIXor7vvvIk8c3BhbiBjbGFzcz0i
YmFkZ2UiPuaWsOeJiDwvc3Bhbj48L2gzPgogICAgPGRpdiBjbGFzcz0ibGluay1yb3ciPgogICAg
ICA8Y29kZSBpZD0idXJsMiI+L29wZHMyLzwvY29kZT4KICAgICAgPGJ1dHRvbiBkYXRhLWNvcHk9
InVybDIiPuWkjeWItumTvuaOpTwvYnV0dG9uPgogICAgPC9kaXY+CiAgICA8cCBzdHlsZT0iY29s
b3I6IzYwN2Q4Yjtmb250LXNpemU6MTNweDttYXJnaW46NHB4IDAgMCI+6YCC6YWNIFJlYWRlc3Tj
gIFmb2xpYXRlLWpz44CB5pyI6K+7562J5pSv5oyBIE9QRFMgMi4wIOeahOWuouaIt+err++8m+eC
ueW8gOS5puexjeWNs+WPr+mAkOmhteWcqOe6v+ivu++8jOaXoOmcgOaVtOacrOS4i+i9veOAgjwv
cD4KCiAgICA8aDM+T1BEUyAxLjLvvIjlhbzlrrnml6flrqLmiLfnq6/vvIk8c3BhbiBjbGFzcz0i
YmFkZ2Ugb2xkIj7lhbzlrrk8L3NwYW4+PC9oMz4KICAgIDxkaXYgY2xhc3M9Imxpbmstcm93Ij4K
ICAgICAgPGNvZGUgaWQ9InVybDEiPi9vcGRzLzwvY29kZT4KICAgICAgPGJ1dHRvbiBkYXRhLWNv
cHk9InVybDEiPuWkjeWItumTvuaOpTwvYnV0dG9uPgogICAgPC9kaXY+CiAgICA8cCBzdHlsZT0i
Y29sb3I6IzYwN2Q4Yjtmb250LXNpemU6MTNweDttYXJnaW46NHB4IDAgMCI+57uZ5Y+q5pSv5oyB
IEF0b20gWE1MIOeahOiAgeWuouaIt+err+S9v+eUqO+8jOWKn+iDveS4juS7peWJjeS4gOiHtOOA
gjwvcD4KICA8L3NlY3Rpb24+CgogIDxzZWN0aW9uPgogICAgPGgyPuW4uOingemYheivu+WZqDwv
aDI+CiAgICA8dWw+CiAgICAgIDxsaT48c3Ryb25nPlJlYWRlc3Q8L3N0cm9uZz7vvJrmlK/mjIEg
aU9TIC8gbWFjT1MgLyBXaW5kb3dz77yM5o6o6I2Q55So5LiK6Z2i55qEIE9QRFMgMi4wIOWcsOWd
gO+8jOWPr+ebtOaOpeWcqOe6v+a1geW8j+mYheivu+OAgjxhIGhyZWY9Imh0dHBzOi8vYXBwcy5h
cHBsZS5jb20vdXMvYXBwL3JlYWRlc3QtZWJvb2stcmVhZGVyL2lkNjczODYyMjc3OSIgdGFyZ2V0
PSJfYmxhbmsiIHJlbD0ibm9vcGVuZXIiPlvkuIvovb1dPC9hPjwvbGk+CiAgICAgIDxsaT48c3Ry
b25nPumdmeivu+WkqeS4i++8iE1vb24rIFJlYWRlcu+8iTwvc3Ryb25nPu+8mkFuZHJvaWQg5bmz
5Y+w77yM55SoIE9QRFMgMS4yIOWcsOWdgOWNs+WPr+OAgjxhIGhyZWY9Imh0dHBzOi8vcGxheS5n
b29nbGUuY29tL3N0b3JlL2FwcHMvZGV0YWlscz9pZD1jb20uZmx5ZXJzb2Z0Lm1vb25yZWFkZXIi
IHRhcmdldD0iX2JsYW5rIiByZWw9Im5vb3BlbmVyIj5b5LiL6L29XTwvYT48L2xpPgogICAgICA8
bGk+PHN0cm9uZz5mb2xpYXRlIC8g5pyI6K+7PC9zdHJvbmc+77ya5L2/55SoIE9QRFMgMi4wIOWc
sOWdgO+8jOaUr+aMgei+ueS4i+i+ueivu+OAgjwvbGk+CiAgICA8L3VsPgogIDwvc2VjdGlvbj4K
CiAgPHNlY3Rpb24+CiAgICA8aDI+6YWN572u5oyH5Y2XPC9oMj4KICAgIDxvbD4KICAgICAgPGxp
PuWcqOmYheivu+WZqOS4rea3u+WKoOaWsOeahCBPUERTIOS5puW6kzwvbGk+CiAgICAgIDxsaT7l
oavlhaXkuIrpnaLlpI3liLbnmoTkuablupPlnLDlnYA8L2xpPgogICAgICA8bGk+5qC55o2u5o+Q
56S65a6M5oiQ6K6k6K+B77yI5aaC5p6c56uZ54K55byA5ZCv5LqG55m75b2V77yJPC9saT4KICAg
ICAgPGxpPuW8gOWni+a1j+iniOWSjOmYheivu+eUteWtkOS5pjwvbGk+CiAgICA8L29sPgogIDwv
c2VjdGlvbj4KCiAgPHNlY3Rpb24gY2xhc3M9Im5vdGUiPgogICAgPGgyPuivt+azqOaEjzwvaDI+
CiAgICA8cD7pnZnor7vlpKnkuIsgQXBwIOS4jeaUr+aMgSBjb29raWUg55m75b2V77yM5aaC5p6c
55SoIE9QRFMgMS4yIOWcsOWdgOi/nuS4jeS4iu+8jOivt+ajgOafpe+8mjwvcD4KICAgIDxvbD4K
ICAgICAgPGxpPuWFs+mXreOAjOengeS6uuWbvuS5pummhuOAjeaooeW8j+OAgjwvbGk+CiAgICAg
IDxsaT7miZPlvIDjgIzlhYHorrjku7vmhI/kuIvovb3jgI3vvIjorr/lrqLml6DpnIDms6jlhozm
iJbnmbvlvZXvvInjgII8L2xpPgogICAgPC9vbD4KICA8L3NlY3Rpb24+CjwvZGl2PgoKPHNjcmlw
dD4KKGZ1bmN0aW9uICgpIHsKICB2YXIgYmFzZSA9IGxvY2F0aW9uLnByb3RvY29sICsgJy8vJyAr
IGxvY2F0aW9uLmhvc3Q7CiAgZG9jdW1lbnQuZ2V0RWxlbWVudEJ5SWQoJ3VybDInKS50ZXh0Q29u
dGVudCA9IGJhc2UgKyAnL29wZHMyLyc7CiAgZG9jdW1lbnQuZ2V0RWxlbWVudEJ5SWQoJ3VybDEn
KS50ZXh0Q29udGVudCA9IGJhc2UgKyAnL29wZHMvJzsKICBkb2N1bWVudC5xdWVyeVNlbGVjdG9y
QWxsKCdidXR0b25bZGF0YS1jb3B5XScpLmZvckVhY2goZnVuY3Rpb24gKGJ0bikgewogICAgYnRu
LmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24gKCkgewogICAgICB2YXIgdGV4dCA9
IGRvY3VtZW50LmdldEVsZW1lbnRCeUlkKGJ0bi5nZXRBdHRyaWJ1dGUoJ2RhdGEtY29weScpKS50
ZXh0Q29udGVudDsKICAgICAgdmFyIHRhID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgndGV4dGFy
ZWEnKTsKICAgICAgdGEudmFsdWUgPSB0ZXh0OyBkb2N1bWVudC5ib2R5LmFwcGVuZENoaWxkKHRh
KTsgdGEuc2VsZWN0KCk7CiAgICAgIHRyeSB7IGRvY3VtZW50LmV4ZWNDb21tYW5kKCdjb3B5Jyk7
IGJ0bi50ZXh0Q29udGVudCA9ICflt7LlpI3liLYnOyB9IGNhdGNoIChlKSB7IGJ0bi50ZXh0Q29u
dGVudCA9ICflpI3liLblpLHotKUnOyB9CiAgICAgIGRvY3VtZW50LmJvZHkucmVtb3ZlQ2hpbGQo
dGEpOwogICAgICBzZXRUaW1lb3V0KGZ1bmN0aW9uICgpIHsgYnRuLnRleHRDb250ZW50ID0gJ+Wk
jeWItumTvuaOpSc7IH0sIDIwMDApOwogICAgfSk7CiAgfSk7Cn0pKCk7Cjwvc2NyaXB0Pgo8L2Jv
ZHk+CjwvaHRtbD4K
B64_EOF
base64 -d "$TMP/page.b64" > "$TMP/index.html" 2>/dev/null || die "base64 解码失败"
docker cp "$TMP/index.html" "$CONTAINER:$PAGE"
docker exec "$CONTAINER" chmod 644 "$PAGE"
ok "新页面已写入（含 OPDS 2.0 地址）"

step "3/4 校验页面内容"
docker exec "$CONTAINER" grep -q 'opds2' "$PAGE" || { docker exec "$CONTAINER" cp "$BAK" "$PAGE"; die "校验失败，已回滚"; }
ok "页面包含 OPDS 2.0 链接"

step "4/4 访问自检"
CODE="$(docker exec "$CONTAINER" sh -c "curl -sS -o /dev/null -w '%{http_code}' http://127.0.0.1/opds-readme 2>/dev/null || echo 000")"
if [ "$CODE" = "200" ]; then
  ok "容器内 /opds-readme 返回 200"
else
  warn "自检返回 $CODE，尝试回滚"
  docker exec "$CONTAINER" cp "$BAK" "$PAGE"
  die "自检未通过，已回滚"
fi

echo
ok "完成。访问 http://10.140.81.11:9800/opds-readme 应能看到 OPDS 2.0 与 1.2 两个地址。"
log "回滚：docker exec $CONTAINER cp '$BAK' '$PAGE'"
