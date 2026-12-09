#!/usr/bin/env bash
# ============================================================================
# repack-delivery.sh —— 重打包 4.8.0-build.03 的完整离线交付物
#
# 用途：源码仓库改号到新版本后，deploy/、onekey-install.sh、manifest 的引用
#       已经指向新包名，但 mybooks-image-<版本>-full-autosplit.tar.gz 这个
#       1.3GB 的 Docker 镜像本体必须由具备 Docker 的环境重新构建导出。
#
# 执行环境：WSL2 Ubuntu / NAS / 任意 Linux + Docker（Windows 原生 bash 不行）
#   在源码仓库根目录执行：
#       bash scripts/repack-delivery.sh
#   可覆盖：
#       OUTDIR=/volume1/docker/delivery bash scripts/repack-delivery.sh
#       MYNEXUS_PKG=/path/to/mynexus-image-latest.tar.gz bash scripts/repack-delivery.sh
#       SKIP_BUILD=1 bash scripts/repack-delivery.sh   # 已构建好镜像，只导出/组装
#
# 产物目录（默认 <仓库上级>/delivery-<版本>/）：
#   mybooks-image-<版本>-full-autosplit.tar.gz (+ .sha256)   ← 本脚本构建导出
#   deploy-stack.tar.gz (+ .sha256)                          ← 本脚本重打
#   onekey-install.sh                                       ← 仓库内已改号版本
#   从这里开始.md                                            ← 由 docs 模板生成
#   verify-production-build02.sh                            ← 生产验收脚本
#   verify-build02.py                                       ← 容器内契约自测（验收脚本依赖）
#   mynexus-image-latest.tar.gz (+ .sha256)                 ← 未改动，需从旧交付目录拷贝
#
# 退出码：0 成功；1 环境/前置检查失败；2 版本或引用不一致；3 构建/导出失败
# ============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

log()  { printf '\n==> %s\n' "$*"; }
ok()   { printf '  [OK] %s\n' "$*"; }
die()  { printf '  [X] %s\n' "$*" >&2; exit "${2:-1}"; }
warn() { printf '  [!] %s\n' "$*"; }

# ---------- 0. 版本号（单一来源：webserver/version.py） ----------
VER=$(sed -n 's/^VERSION = "\(.*\)"/\1/p' webserver/version.py | head -1)
[ -n "$VER" ] || die "读不到 webserver/version.py 的 VERSION" 1
case "$VER" in
    */*|*:*|*" "*) die "版本号含非法字符: $VER" 2 ;;
esac
TAG="mybooks:${VER}-full-autosplit"
PKG="mybooks-image-${VER}-full-autosplit.tar.gz"
STACK_PKG="deploy-stack.tar.gz"
OUTDIR=${OUTDIR:-$(cd "$ROOT/.." && pwd)/delivery-${VER}}
DELIVER_DOC="$ROOT/docs/交付包-从这里开始.md"

log "版本 $VER / 镜像 $TAG"
echo "  仓库  : $ROOT"
echo "  输出  : $OUTDIR"

# ---------- 1. 环境与一致性前置检查 ----------
log "1/6 前置检查"
command -v docker >/dev/null 2>&1 || die "找不到 docker：请在 WSL2 / NAS 的 Linux 环境执行" 1
docker info >/dev/null 2>&1 || die "docker daemon 不可用（WSL2 需先启动 Docker Desktop 或 dockerd）" 1
command -v sha256sum >/dev/null 2>&1 || die "找不到 sha256sum" 1
command -v python3 >/dev/null 2>&1 || warn "找不到 python3，跳过容器外版本锁检查（构建时 Dockerfile 仍会校验）"
if command -v python3 >/dev/null 2>&1; then
    python3 scripts/check-version-lock.py >/dev/null 2>&1 \
        || die "版本锁检查未通过：先跑 python3 scripts/check-version-lock.py 看具体差异" 2
    ok "版本锁通过（全部载体均为 $VER）"
fi

# 发布清单的 revision 必须与运行期版本一致，否则「版本与更新」页会误判
MANIFEST_REV=$(python3 -c "import json;print(json.load(open('update/manifest.json',encoding='utf-8'))['revision'])" 2>/dev/null || true)
[ "$MANIFEST_REV" = "$VER" ] || die "manifest revision=$MANIFEST_REV 与 VERSION=$VER 不一致" 2
ok "manifest revision 一致"

# 活动引用里不能残留旧包名（历史归档 CHANGELOG/opds2-hotfix 不在扫描范围）
STALE=$(grep -rn "4\.7\.0-build\.11-full-autosplit\|mybooks-image-4\.7\.0-build\.09" \
        deploy onekey-install.sh README.md update/manifest.json 2>/dev/null || true)
[ -z "$STALE" ] || die "以下文件仍残留旧版本引用，请先改号：\n$STALE" 2
ok "deploy/ + onekey-install.sh + manifest 引用均为 $VER"

# ---------- 2. 构建镜像 ----------
IMG_EXISTS=0
docker image inspect "$TAG" >/dev/null 2>&1 && IMG_EXISTS=1
if [ "${SKIP_BUILD:-0}" = "1" ]; then
    [ "$IMG_EXISTS" = "1" ] || die "SKIP_BUILD=1 但本机没有镜像 $TAG" 1
    ok "跳过构建，沿用已有镜像 $TAG"
else
    log "2/6 构建镜像（Dockerfile production 阶段，需能拉取 mybooks_base）"
    echo "  docker build --target production --build-arg GIT_VERSION=$VER -t $TAG ."
    docker build --target production \
        --build-arg GIT_VERSION="$VER" \
        --build-arg BUILD_COUNTRY="${BUILD_COUNTRY:-CN}" \
        -t "$TAG" . || die "docker build 失败" 3
    ok "构建完成: $TAG"
fi

# 镜像内版本必须是本次交付版本（防止误用旧镜像 / 复用缓存层）
IN_IMG=$(docker run --rm --network none "$TAG" \
         sh -c 'sed -n "s/^VERSION = \"\(.*\)\"/\1/p" /var/www/mybooks/webserver/version.py' 2>/dev/null || true)
[ "$IN_IMG" = "$VER" ] || die "镜像内 version.py=$IN_IMG，期望 $VER（可能命中旧缓存层，请 docker build --no-cache 重试）" 2
ok "镜像内运行期版本 = $VER"

# ---------- 3. 导出镜像包 + sha256 ----------
log "3/6 导出离线镜像包（docker save | gzip，约 1.3GB，需几分钟）"
mkdir -p "$OUTDIR"
rm -f "$OUTDIR/$PKG" "$OUTDIR/$PKG.sha256"
set -o pipefail
docker save "$TAG" | gzip -1 > "$OUTDIR/$PKG" || die "docker save / gzip 失败（检查磁盘空间）" 3
chmod 644 "$OUTDIR/$PKG"
( cd "$OUTDIR" && sha256sum "$PKG" > "$PKG.sha256" )
ok "$PKG ($(du -m "$OUTDIR/$PKG" | awk '{print $1}') MB)"

# ---------- 4. 重打 deploy-stack.tar.gz ----------
# 顶层目录名必须是 deploy-stack（onekey-install.sh 里解压后按这个名字找 install.sh）。
# 用临时目录做父级，避免 --transform 影响目录内相对路径。
log "4/6 重打部署栈包"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cp -a "$ROOT/deploy/mybooks-mynexus-stack" "$TMP/deploy-stack"
tar -czf "$OUTDIR/$STACK_PKG" -C "$TMP" deploy-stack
chmod 644 "$OUTDIR/$STACK_PKG"
( cd "$OUTDIR" && sha256sum "$STACK_PKG" > "$STACK_PKG.sha256" )
ok "$STACK_PKG ($(du -k "$OUTDIR/$STACK_PKG" | awk '{print $1}') KB)"

# ---------- 5. 组装文档与脚本 ----------
log "5/6 组装一键脚本 / 说明文档 / 验收脚本"
cp "$ROOT/onekey-install.sh" "$OUTDIR/onekey-install.sh"
chmod 644 "$OUTDIR/onekey-install.sh"
cp "$ROOT/scripts/verify-production-build02.sh" "$OUTDIR/verify-production-build02.sh"
chmod 644 "$OUTDIR/verify-production-build02.sh"
# 生产验收脚本会在容器内执行这份契约自测；交付目录里没有源码树，必须随包带上
cp "$ROOT/scripts/verify-build02.py" "$OUTDIR/verify-build02.py"
chmod 644 "$OUTDIR/verify-build02.py"
if [ -f "$DELIVER_DOC" ]; then
    sed -e "s/{{VER}}/$VER/g" -e "s/{{TAG}}/$TAG/g" -e "s/{{PKG}}/$PKG/g" \
        "$DELIVER_DOC" > "$OUTDIR/从这里开始.md"
    ok "从这里开始.md（模板占位符已替换）"
else
    warn "缺少 $DELIVER_DOC，交付目录里没有《从这里开始.md》"
fi

# MyNexus 镜像本轮未改动，不重新构建；可从旧交付目录带过来
if [ -n "${MYNEXUS_PKG:-}" ] && [ -f "${MYNEXUS_PKG}" ]; then
    cp "${MYNEXUS_PKG}" "$OUTDIR/mynexus-image-latest.tar.gz"
    ( cd "$OUTDIR" && sha256sum mynexus-image-latest.tar.gz > mynexus-image-latest.tar.gz.sha256 )
    ok "已带入 mynexus-image-latest.tar.gz"
else
    warn "mynexus-image-latest.tar.gz 未改动，请从 4.7.0-build.11 交付目录拷贝（连同 .sha256）到本目录"
    warn "  或重跑：MYNEXUS_PKG=/path/to/mynexus-image-latest.tar.gz bash scripts/repack-delivery.sh"
fi

# ---------- 6. 交付目录自检 ----------
log "6/6 交付目录自检"
( cd "$OUTDIR" && sha256sum -c "$PKG.sha256" && sha256sum -c "$STACK_PKG.sha256" ) \
    || die "sha256 校验失败" 3
ok "sha256 全部通过"

# 包内镜像 tag 与 deploy/.env 的 MYBOOKS_IMAGE 一致
ENV_TAG=$(grep -E '^MYBOOKS_IMAGE=' "$TMP/deploy-stack/.env" | head -1 | sed 's/^[^=]*=//' | tr -d '\r')
[ "$ENV_TAG" = "$TAG" ] || die "deploy-stack/.env 的 MYBOOKS_IMAGE=$ENV_TAG 与镜像 tag $TAG 不一致" 2
ok "deploy-stack/.env 镜像 tag 一致"

# 一键脚本里的包名必须是本次导出文件名
grep -qF "$PKG" "$OUTDIR/onekey-install.sh" || die "onekey-install.sh 里的 MYBOOKS_TAR 与产物不一致" 2
ok "onekey-install.sh 包名一致"

echo ""
echo "================ 交付目录 ================"
( cd "$OUTDIR" && ls -la )
echo "=========================================="
echo ""
echo "下一步：把整个目录拷到 NAS（与旧交付目录同级），补齐 mynexus 镜像包后执行："
echo "    cd $(basename "$OUTDIR") && bash onekey-install.sh"
echo "    sh verify-production-build02.sh"
echo ""
echo "详见 docs/4.8.0-build.02-交付与生产验证.md"
