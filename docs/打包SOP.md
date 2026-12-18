# 打包 SOP（权威流程）

> 目的：把交付包重建流程固化，避免每次重新摸索脚本。**每次打包照此执行即可。**
> 最近一次实走：2026-12-19，产出 `4.8.0-build.08`（含 4.8.2 跟随项）。

## 0. 前置条件

- **WSL2 Ubuntu + Docker**：所有 docker 操作必须在 WSL **root** 下执行（当前用户 `anan` 无权访问 docker.sock）。
  命令统一用 `wsl -u root -e bash -lc '...'`。
- **磁盘**：WSL ext4 根分区（`/dev/sdd` ~1TB）充裕即可；C 盘只需放交付包（~2.1G/版）。
- **源码目录**：WSL 内 `/root/audiobook-src`（每次由 `wsl_prepare_src.sh` 从 git archive 重建，无需常驻）。
- **底座镜像**：`mybooks:4.8.0-build.07-full-autosplit`（WSL 本地已 load，3.17GB）。增量构建以它为底座。
- **MyNexus 镜像**：`mynexus-image-latest.tar.gz`（未改动时从上一版交付包带入）。

## 1. 升版（版本载体同步）

```bash
cd <仓库>/audiobook-src
python scripts/check-version-lock.py --set 4.8.0-build.08   # 一条命令改核心 8 载体
python scripts/check-version-lock.py                          # 复检
```

`--set` 覆盖的 8 载体：`webserver/version.py`、`docker-compose.yml`、`.env.example`、`Dockerfile`、
`app/package.json`、`app/package-lock.json`、`Makefile`、`scripts/check-version-lock.py` 常量、`tests/test_version_lock.py`。

**`--set` 不碰、必须手工同步的**（用批量替换，保留原换行）：

- `deploy/mybooks-mynexus-stack/` 下：`.env`、`docker-compose.yml`、`install.sh`、`scripts/backup.sh`、
  `README-部署说明.md`、`备份与恢复说明.md`
- `onekey-install.sh`（`MYBOOKS_TAR` 包名）
- `update/manifest.json`（`revision` + `version` + 部署示例路径）
- `scripts/verify-build02.py`、`scripts/verify-production-build02.sh`、`scripts/repack-delivery.sh` 注释
- `CHANGELOG.md` 顶部「当前版本」+ 新增版本条目；判定报告里的交付版本说明

**保留旧版本号的历史记录**（不要改）：CHANGELOG 历史条目、`scripts/upstream/verify-python-names-baseline.json` 的 note、
`tests/test_verify_python_names.py` 的「当时事故」描述。

批量替换模板（Windows bash 下，避免 CRLF）：

```python
from pathlib import Path
for rel in FILES:
    p = Path(rel); text = p.read_text(encoding="utf-8")
    with open(p, "w", encoding="utf-8", newline="") as f:
        f.write(text.replace("4.8.0-build.07", "4.8.0-build.08"))
```

**复检清单**（全过才提交）：版本锁 7 项 OK、manifest JSON 合法且 revision==version、
`repack-delivery.sh` 的 stale 检查无残留、`deploy/.env` 的 `MYBOOKS_IMAGE` 与目标 tag 一致。

## 2. 提交（必须！导出用 git archive HEAD）

```bash
git add -A && git commit -m "chore(release): 升版 ... "
```

`wsl_prepare_src.sh` 用 `git archive HEAD` 导出——**不提交就会导出旧版本**。

## 3. 同步源码到 WSL

```bash
wsl -u root -e bash -lc "bash /mnt/c/Users/anan/WorkBuddy/2026-12-06-07-28-44/wsl_prepare_src.sh"
```

确认输出：`version.py` 是新号、dist 文件数 ~790、`HEAD` 是新提交。

## 4. 增量构建镜像（以旧版为底座，无外网依赖）

写临时 `Dockerfile.incremental-bNN`（不入库），FROM 上一版镜像，COPY 变更的运行时目录：

```
FROM mybooks:4.8.0-build.07-full-autosplit
LABEL org.opencontainers.image.version="4.8.0-build.08" ...
COPY server.py /var/www/mybooks/
COPY docker/ /var/www/mybooks/docker/
COPY webserver/ /var/www/mybooks/webserver/
COPY update/ /var/www/mybooks/update/
COPY tools/ /var/www/mybooks/tools/
COPY conf/nginx/mybooks.conf /etc/nginx/conf.d/
COPY conf/supervisor/mybooks.conf /etc/supervisor/conf.d/
COPY conf/logrotate/mybooks-nginx /etc/logrotate.d/
RUN chmod +x /var/www/mybooks/docker/start.sh && rm -f /etc/nginx/conf.d/default.conf
```

> ⚠️ 不要用 `RUN echo 'VERSION = ...' > version.py` 覆盖——`COPY webserver/` 已带入完整版本文件，
> echo 会把它截成单行丢掉注释结构。

```bash
wsl -u root -e bash -lc "cp <win>/Dockerfile.incremental-b08 /root/ && \
  cd /root/audiobook-src && \
  docker build -f /root/Dockerfile.incremental-b08 -t mybooks:4.8.0-build.08-full-autosplit ."
```

**镜像内校验**：version.py / manifest revision 新号、关键修复标记存在、`py_compile` OK、dist 文件数、
pdfjs viewer 存在。（`nginx -t` 在无 SSL 证书的裸容器里必然 FAIL，是底座既有现象，非回归。）

## 5. 导出交付包（repack-delivery.sh）

```bash
wsl -u root -e bash -lc '
export SKIP_BUILD=1
export OUTDIR=/mnt/c/Users/anan/WorkBuddy/2026-12-06-07-28-44/delivery-4.8.0-build.08
export MYNEXUS_PKG="/mnt/d/pyyhon程序/audiobook-deploy-4.8.0-build.03/mynexus-image-latest.tar.gz"
cd /root/audiobook-src && bash scripts/repack-delivery.sh'
```

- `SKIP_BUILD=1`：镜像已在第 4 步构建好，只导出/组装（否则会走外网依赖的 production 构建）。
- `MYNEXUS_PKG`：从上一版交付目录带 mynexus 镜像（若未重建）。
- 脚本自动做：docker save|gzip 镜像、重打 deploy-stack、组装脚本/文档、sha256 校验、tag 一致性检查。
- 耗时 ~4 分钟（1.5GB gzip），会自动转后台，等通知即可。

## 6. 复制到 D 盘部署目录

```bash
cp -r "<工作区>/delivery-4.8.0-build.08" "D:/pyyhon程序/audiobook-deploy-4.8.0-build.08"
cd "D:/pyyhon程序/audiobook-deploy-4.8.0-build.08" && sha256sum -c *.sha256   # 全部 OK
```

## 7. 提交 + 推送双端 + 写日志

版本提交在第 2 步已做；打包产物不入库。最后推 GitHub/Gitee master、写 `.workbuddy/memory/YYYY-MM-DD.md`。

## 8. MyNexus 跟随（上游 `PoxenStudio/MyNexus`）

**关键事实**：我们的部署栈用 `MYNEXUS_IMAGE=poxenstudio/mynexus:latest`（官方 tag），
**不对 mynexus 做 fork 定制**——所以跟随 = 用上游源码重建官方同名镜像，无需三方合并。

- 上游仓库：`https://github.com/PoxenStudio/MyNexus`，本地镜像 `upstream-mynexus/`。
- 版本标识：镜像 label `org.opencontainers.image.version`（旧交付是 v0.1.0，上游已到 0.3.0）。
- 构建依赖：官方 base `docker.1ms.run/poxenstudio/mynexus_base:latest`（**已含 tiktoken 缓存**，
  无需重建 base）、`golang:1.25-alpine`、`node:20-alpine`（均用国内源 `docker.1ms.run`）。

步骤：

```bash
# 1) 同步源码（WSL root 访问 Windows git 仓库需先加 safe.directory）
wsl -u root -e bash -lc '
git config --global --add safe.directory /mnt/c/Users/anan/WorkBuddy/.../upstream-mynexus
rm -rf /root/mynexus-src && mkdir -p /root/mynexus-src
cd /mnt/c/Users/anan/WorkBuddy/.../upstream-mynexus
git archive --format=tar HEAD | tar -x -C /root/mynexus-src'

# 2) 构建（base 用官方已缓存版，跳过 build-base 的外网 apt/pip）
wsl -u root -e bash -lc '
cd /root/mynexus-src
docker build --build-arg VERSION=0.3.0 \
  --build-arg BASE_IMAGE=docker.1ms.run/poxenstudio/mynexus_base:latest \
  -f Dockerfile -t poxenstudio/mynexus:latest -t poxenstudio/mynexus:0.3.0 .'

# 3) 导出覆盖交付包里的 mynexus-image-latest.tar.gz（两个交付目录都要）
wsl -u root -e bash -lc '
docker save poxenstudio/mynexus:latest | gzip -1 > <交付目录>/mynexus-image-latest.tar.gz
cd <交付目录> && sha256sum mynexus-image-latest.tar.gz > mynexus-image-latest.tar.gz.sha256'
```

> 旧版 MyNexus 从 v0.1.0 跨到 0.3.0，含安全修复（API Token 鉴权）、离线构建（tiktoken 缓存）、
> WebUI 重构、EPUB 解析修复——全部值得跟随。若某次上游改动是纯 UI 微调且与 ours 无冲突，
> 直接整包重建即可（我们无定制层）。

## 常见坑

1. **不提交就导出** → git archive 拿到旧版本，镜像号错。
2. **echo 覆盖 version.py** → 文件被截成单行。
3. **普通用户跑 docker** → permission denied，必须 `wsl -u root`。
4. **WSL 源码目录 stale** → 每次都从 `wsl_prepare_src.sh` 重建，不要手动改 `/root/audiobook-src`。
5. **CRLF 污染** → 批量替换用 `newline=""` 保留原换行，版本锁脚本写文件用 `newline="\n"`。
6. **nginx -t FAIL** → 裸容器无 SSL 证书，底座既有现象，忽略。
