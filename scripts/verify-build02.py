#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""4.9.0-build.03 契约验证（纯标准库，无 tornado/jinja2/pytest 依赖）。

用途：
  1) 打包机 / NAS / 容器里都能直接跑：python3 scripts/verify-build02.py
  2) 也可喂给容器：
       docker exec -e REPO_ROOT=/var/www/mybooks -i mybooks python3 - \
           < scripts/verify-build02.py
  3) 只验证本轮两项重点改动的逻辑契约 + 版本/引用一致性，不连数据库、不启服务。
     HTTP 层的实机验收由 scripts/verify-production-build02.sh 负责。
  4) 容器内（REPO_ROOT=/var/www/mybooks）运行时会自动跳过「仓库布局引用」检查：
     Dockerfile / deploy/ / onekey-install.sh 只存在于源码树，不在镜像里。

做法：从源码 AST 提取补丁函数，注入最小 stub 后直接执行。这样即使运行环境
缺 tornado/jinja2，也能真实验证代码逻辑，而不是只做文本 grep。
"""
import ast
import json
import logging
import os
import re
import sys
import time
from pathlib import Path
from urllib.parse import urlsplit

if os.environ.get("REPO_ROOT"):
    REPO = Path(os.environ["REPO_ROOT"]).resolve()
else:
    REPO = Path(__file__).resolve().parent.parent

OK = 0


def expect(label, cond):
    global OK
    if not cond:
        print("  FAIL  " + label)
        raise AssertionError(label)
    OK += 1
    print("  OK    " + label)


def source(rel):
    return (REPO / rel).read_text(encoding="utf-8")


def extract(rel, name, env=None):
    tree = ast.parse(source(rel), filename=rel)
    node = next(
        (n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == name),
        None,
    )
    assert node is not None, f"{rel}: 找不到函数/方法 {name}"
    ns = dict(env or {})
    exec(compile(ast.Module(body=[node], type_ignores=[]), rel, "exec"), ns)
    return ns[name]


CONF = {}
to_unicode = lambda b: b.decode("utf-8") if isinstance(b, bytes) else str(b)
common = {
    "CONF": CONF,
    "time": time,
    "to_unicode": to_unicode,
    "COOKIE_EXPIRE_SECONDS": 7 * 86400,
}
opds_env = {"CONF": CONF, "logging": logging, "urlsplit": urlsplit}


def set_conf(d):
    CONF.clear()
    CONF.update(d)


class FakeHandler:
    """模拟 BaseHandler 的 cookie / header / write 接口。"""

    def __init__(self, cookie=None):
        self.cookie = cookie
        self.written = None
        self.headers = {}
        self.body = None

    def set_secure_cookie(self, name, value, **kw):
        self.written = (name, value)

    def get_secure_cookie(self, name, **kw):
        return None if self.cookie is None else self.cookie.encode("utf-8")

    def set_header(self, k, v):
        self.headers[k] = v

    def write(self, s):
        self.body = s


# ---------------------------------------------------------------------------
print("=== 1. 邀请凭证轮换（talebook 4183c490 / #1085） ===")
rotate = extract(
    "webserver/base/setting_saver.py", "rotate_invite_grant_version", {"CONF": CONF}
)
expect("关闭→重新启用：生成新版本",
       bool(dict(rotate({"INVITE_MODE": True, "INVITE_CODE": "new"},
                        {"INVITE_MODE": False, "INVITE_CODE": "old"})).get("INVITE_GRANT_VERSION")))
expect("启用中换访问码：生成新版本",
       bool(dict(rotate({"INVITE_MODE": True, "INVITE_CODE": "new"},
                        {"INVITE_MODE": True, "INVITE_CODE": "old"})).get("INVITE_GRANT_VERSION")))
expect("访问码未变：不轮换",
       "INVITE_GRANT_VERSION" not in dict(rotate(
           {"INVITE_MODE": True, "INVITE_CODE": "same"},
           {"INVITE_MODE": True, "INVITE_CODE": "same"})))
expect("关闭私人图书馆：不轮换",
       "INVITE_GRANT_VERSION" not in dict(rotate(
           {"INVITE_MODE": False}, {"INVITE_MODE": True, "INVITE_CODE": "old"})))
r1 = dict(rotate({"INVITE_MODE": True, "INVITE_CODE": "a"},
                 {"INVITE_MODE": False, "INVITE_CODE": "a"}))
r2 = dict(rotate({"INVITE_MODE": True, "INVITE_CODE": "a"},
                 {"INVITE_MODE": False, "INVITE_CODE": "a"}))
expect("两次轮换得到不同版本", r1["INVITE_GRANT_VERSION"] != r2["INVITE_GRANT_VERSION"])

mark_invited = extract("webserver/handlers/base.py", "mark_invited", common)
invited_code_is_ok = extract("webserver/handlers/base.py", "invited_code_is_ok", common)


def issue(d):
    set_conf(d)
    h = FakeHandler()
    mark_invited(h)
    return h.written[1]


def check(d, cookie):
    set_conf(d)
    return invited_code_is_ok(FakeHandler(cookie))


legacy = str(int(time.time()))
expect("升级前的纯时间戳 cookie：轮换前有效", check({"INVITE_GRANT_VERSION": ""}, legacy))
expect("升级前的纯时间戳 cookie：轮换后失效", not check({"INVITE_GRANT_VERSION": "v1"}, legacy))
c1 = issue({"INVITE_GRANT_VERSION": "v1"})
expect("新 cookie 带版本后缀", c1.endswith(":v1"))
expect("当前版本 cookie 有效", check({"INVITE_GRANT_VERSION": "v1"}, c1))
expect("再次轮换后旧 cookie 立即失效", not check({"INVITE_GRANT_VERSION": "v2"}, c1))
expect("从未轮换时签发纯时间戳", issue({"INVITE_GRANT_VERSION": ""}).isdecimal())
for bad in ("not-a-number", ":", "123:", "123:v1:extra", "", "1:2:3:4"):
    expect("畸形 cookie 被拒且不抛异常: %r" % bad,
           not check({"INVITE_GRANT_VERSION": "v1"}, bad))
expired = "%d:v1" % (int(time.time()) - 7 * 86400 - 60)
expect("过期 cookie 被拒", not check({"INVITE_GRANT_VERSION": "v1"}, expired))
# 版本必须精确匹配，不能只比时间戳
mismatch = "%d:other" % int(time.time())
expect("版本不匹配的 cookie 被拒", not check({"INVITE_GRANT_VERSION": "v1"}, mismatch))

print("=== 2. 源码接线完整性（防止「使用处合入、定义处丢失」） ===")
ss = source("webserver/base/setting_saver.py")
expect("INVITE_GRANT_VERSION 已登记进 PERSISTABLE_KEYS",
       re.search(r"PERSISTABLE_KEYS\s*=.*INVITE_GRANT_VERSION", ss, re.S) is not None)
expect("settings.py 有默认键", "'INVITE_GRANT_VERSION'" in source("webserver/settings.py"))
expect("admin.py 至少两处调用轮换",
       source("webserver/handlers/admin.py").count("rotate_invite_grant_version(") >= 2)
expect("base.py 签发带版本", "INVITE_GRANT_VERSION" in source("webserver/handlers/base.py"))

print("=== 3. OPDS 2.0 URL 安全校验 ===")
public_prefix = extract("webserver/handlers/opds2.py", "public_prefix", opds_env)
assert_safe_href = extract("webserver/handlers/opds2.py", "assert_safe_href", opds_env)
set_conf({"opds_url_prefix": ""})
expect("空前缀保持相对路径", public_prefix() == "")
set_conf({"opds_url_prefix": " https://books.example.com/base/ "})
expect("合法绝对 URL 去空白与尾斜杠", public_prefix() == "https://books.example.com/base")
for bad in ("//evil.example.com", "javascript:alert(1)",
            "https://u:p@evil.com/x", "https://ok.com/x?y=1", "ftp://x/y"):
    set_conf({"opds_url_prefix": bad})
    expect("拒绝不安全前缀: %r" % bad, public_prefix() == "")
expect("相对路径 href 通过校验", assert_safe_href("/opds2/nav/abc") == "/opds2/nav/abc")
expect("合法绝对 href 通过校验",
       assert_safe_href("https://books.example.com/opds2/nav") == "https://books.example.com/opds2/nav")
for bad in ("javascript:alert(1)", "https://u:p@evil.com/x", "ftp://x/y"):
    try:
        assert_safe_href(bad)
        expect("拒绝不安全 href: %r" % bad, False)
    except ValueError:
        expect("拒绝不安全 href: %r" % bad, True)

print("=== 4. OPDS 2.0 响应头（Cache-Control / Content-Type） ===")
write_feed = extract(
    "webserver/handlers/opds2.py", "write_feed",
    {"OPDS2_TYPE": "application/opds+json", "json": json, "logging": logging},
)
h = FakeHandler()
feed = {"metadata": {"title": "x"}, "links": []}
write_feed(h, feed, updated=None)
expect("Cache-Control: private, no-cache",
       h.headers.get("Cache-Control") == "private, no-cache")
expect("Content-Type: application/opds+json; charset=UTF-8",
       h.headers.get("Content-Type") == "application/opds+json; charset=UTF-8")
expect("响应体为合法 JSON", isinstance(json.loads(h.body), dict))

print("=== 5. OPDS 2.0 metadata 分页字段 + last offset 页对齐 ===")
nav_link = lambda href, title, rel=None, type_=None, **kw: {"href": href, "rel": rel}
class _FakeSelf:
    def pagination_links(self, page_url, offsets, up_url):
        return [{"rel": "self", "href": page_url}]
class Off:
    def __init__(self, total, size, offset, prev, nxt):
        self.total, self.page_size, self.offset = total, size, offset
        self.previous_offset, self.next_offset = prev, nxt

apply_pagination = extract(
    "webserver/handlers/opds2.py", "apply_pagination",
    {**opds_env, "nav_link": nav_link, "BASE": "/opds2"},
)
for total, size, offset, want_last, want_page in [
    (23, 10, 20, 20, 3),
    (25, 10, 0, 20, 1),
    (0, 10, 0, 0, 1),
    (7, 10, 0, 0, 1),
]:
    f = {"metadata": {"title": "x"}, "links": []}
    apply_pagination(_FakeSelf(), f, "/opds2/nav/a",
                     Off(total, size, offset, max(0, offset - size), -1), "/opds2")
    expect("metadata numberOfItems=%d" % total, f["metadata"]["numberOfItems"] == total)
    expect("metadata itemsPerPage=%d" % size, f["metadata"]["itemsPerPage"] == size)
    expect("metadata currentPage=%d (total=%d,offset=%d)" % (want_page, total, offset),
           f["metadata"]["currentPage"] == want_page)

pagination_links = extract(
    "webserver/handlers/opds2.py", "pagination_links",
    {"nav_link": nav_link, "BASE": "/opds2", "_": lambda s: s},
)
for total, size, want_last in [(23, 10, 20), (25, 10, 20), (0, 10, 0), (7, 10, 0), (30, 10, 20)]:
    links = pagination_links(_FakeSelf(), "/opds2/nav/a",
                             Off(total, size, 0, -10, -1), "/opds2")
    last = next(l["href"] for l in links if l["rel"] == "last")
    expect("last offset 页对齐 (total=%d,size=%d → %d)" % (total, size, want_last),
           last.endswith("?offset=%d" % want_last))
expect("分页 links 含 start/up/self/first/last",
       {"start", "up", "self", "first", "last"}.issubset({l["rel"] for l in pagination_links(
           _FakeSelf(), "/opds2/nav/a", Off(23, 10, 0, -10, 10), "/opds2")}))
expect("有下一页时含 next",
       any(l["rel"] == "next" for l in pagination_links(
           _FakeSelf(), "/opds2/nav/a", Off(23, 10, 0, -10, 10), "/opds2")))

print("=== 6.5 内部模块引用完整性（防「使用处合入、定义处丢失」） ===")
# 4.9.0-build.03 事故：user.py 引用了 webserver.base.auth_security 的 3 个符号，
# 但模块本身从未合入，tornado import 阶段崩溃、反复重启，nginx 502。
# 契约自测此前只测函数逻辑，没测「被引用的模块是否存在」，故漏网。
# 这里做静态扫描：所有 from webserver.X import / import webserver.X 的 X，
# 必须能在仓库里找到对应 .py 文件或目录（namespace package 也算存在）。
def _module_present(name):
    rel = Path(name.replace(".", "/"))
    return (REPO / rel).with_suffix(".py").is_file() or (REPO / rel).is_dir()

_missing_refs = []
_checked_refs = 0
for _py in (REPO / "webserver").rglob("*.py"):
    try:
        _tree = ast.parse(_py.read_text(encoding="utf-8"), filename=str(_py))
    except (SyntaxError, UnicodeDecodeError):
        continue
    for _n in ast.walk(_tree):
        _mods = []
        if isinstance(_n, ast.ImportFrom) and _n.module and _n.module.startswith("webserver"):
            _mods.append(_n.module)
        elif isinstance(_n, ast.Import):
            _mods += [a.name for a in _n.names if a.name.startswith("webserver")]
        for _m in _mods:
            _checked_refs += 1
            if not _module_present(_m):
                _missing_refs.append((str(_py.relative_to(REPO)), _m))
expect("webserver 内部模块引用全部有定义（扫描 %d 处）" % _checked_refs,
       not _missing_refs)

# 符号级检查：build.02 现场第二个 bug 是 baidu_pan_open.py 引用了
# constants.BAIDU_PAN_CREDENTIAL_KEYS，但常量没合入（模块存在、符号缺失）。
_constants_tree = ast.parse(source("webserver/constants.py"))
_constants_names = set()
for _n in ast.walk(_constants_tree):
    if isinstance(_n, (ast.Assign, ast.AnnAssign)):
        _targets = _n.targets if isinstance(_n, ast.Assign) else [_n.target]
        for _t in _targets:
            if isinstance(_t, ast.Name):
                _constants_names.add(_t.id)
_missing_const_symbols = {}
for _py in (REPO / "webserver").rglob("*.py"):
    try:
        _tree = ast.parse(_py.read_text(encoding="utf-8"), filename=str(_py))
    except (SyntaxError, UnicodeDecodeError):
        continue
    for _n in ast.walk(_tree):
        if (isinstance(_n, ast.Attribute) and isinstance(_n.value, ast.Name)
                and _n.value.id == "constants" and _n.attr not in _constants_names):
            _missing_const_symbols.setdefault(_n.attr, str(_py.relative_to(REPO)))
expect("constants.* 符号引用全部有定义（缺失 %d 个）" % len(_missing_const_symbols),
       not _missing_const_symbols)
for _sym, _f in _missing_const_symbols.items():
    print("    MISSING constants.%s <- %s" % (_sym, _f))
if _missing_refs:
    for _f, _m in _missing_refs[:10]:
        print("    MISSING %s <- %s" % (_m, _f))

print("=== 6.6 运行时方法/属性契约（防「静态全过、运行时 500」） ===")
# 4.9.0-build.03 事故复盘：上一版 62 项静态契约全过，但 NAS 上登录抛
# NameError: name verified is not defined，/opds2/nav/... 抛 500。
# 原因分别是：合并进来了 user.verify_password()/user.upgrade_password() 调用
# 却没给 Reader 定义方法；以及 opds2.apply_pagination() 用了 Offsets.total /
# Offsets.page_size，而真实 Offsets 类只有 offset/next_offset 等属性。
# 前一轮守卫只检查「模块存在」「constants 符号存在」，这两类「对象方法/属性」
# 漏检，故补本节。注意：分页函数测试用的是带 total/page_size 的 Fake Off，
# 必须额外校验真实类，不能只靠 Fake。

def _class_node(rel, cls_name):
    tree = ast.parse(source(rel), filename=rel)
    cls = next((n for n in ast.walk(tree)
                if isinstance(n, ast.ClassDef) and n.name == cls_name), None)
    assert cls is not None, "%s: 找不到类 %s" % (rel, cls_name)
    return cls

_reader_methods = {
    n.name for n in _class_node("webserver/models.py", "Reader").body
    if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))
}
for _m in ("verify_password", "upgrade_password"):
    expect("Reader.%s 存在（user.py 登录/改密调用）" % _m, _m in _reader_methods)

_offsets_init = next(
    (n for n in _class_node("webserver/handlers/opds.py", "Offsets").body
     if isinstance(n, ast.FunctionDef) and n.name == "__init__"), None)
assert _offsets_init is not None
_offsets_attrs = {
    n.attr for n in ast.walk(_offsets_init)
    if isinstance(n, ast.Attribute) and isinstance(n.value, ast.Name)
    and n.value.id == "self" and isinstance(n.ctx, ast.Store)
}
expect("真实 Offsets 类含 total/page_size（apply_pagination 依赖）",
       {"total", "page_size"}.issubset(_offsets_attrs))

_signin = _class_node("webserver/handlers/user.py", "SignIn")
_post = next((n for n in _signin.body
              if isinstance(n, ast.FunctionDef) and n.name == "post"), None)
assert _post is not None
_verified_nodes = sorted(
    (n for n in ast.walk(_post) if isinstance(n, ast.Name) and n.id == "verified"),
    key=lambda n: (n.lineno, n.col_offset),
)
_assigned_verified = False
_verified_ok = True
for _n in _verified_nodes:
    if isinstance(_n.ctx, ast.Store):
        _assigned_verified = True
    elif isinstance(_n.ctx, ast.Load) and not _assigned_verified:
        _verified_ok = False
expect("SignIn.post 中 verified 先赋值后使用（防登录 NameError 500）",
       bool(_verified_nodes) and _verified_ok)

print("=== 6. 版本与引用一致性 ===")
ver = re.search(r'^VERSION = "([^"]+)"', source("webserver/version.py"), re.M).group(1)
manifest = json.loads(source("update/manifest.json"))
expect("manifest.revision == VERSION", manifest["revision"] == ver)
expect("manifest.version == VERSION", manifest["version"] == ver)
expect("manifest.deploy_commands 非空且含重打包脚本",
       any("repack-delivery.sh" in c for c in manifest["deploy_commands"]))

# 仓库布局（Dockerfile / deploy/ / onekey-install.sh）只存在于源码树，镜像内的
# /var/www/mybooks 不含这些文件。生产验收脚本把本文件喂进容器执行时（REPO_ROOT
# 指向镜像内目录），跳过这组检查，只保留上面镜像内可验证的版本/清单部分。
if (REPO / "Dockerfile").is_file():
    expect("Dockerfile ARG GIT_VERSION 默认值 == VERSION",
           re.search(r'ARG GIT_VERSION="%s"' % re.escape(ver), source("Dockerfile")) is not None)
    expect("deploy/.env 的 MYBOOKS_IMAGE == mybooks:<VER>-full-autosplit",
           re.search(r"^MYBOOKS_IMAGE=mybooks:%s-full-autosplit$" % re.escape(ver),
                     source("deploy/mybooks-mynexus-stack/.env"), re.M) is not None)
    expect("onekey-install.sh 的 MYBOOKS_TAR == 本版包名",
           'MYBOOKS_TAR="mybooks-image-%s-full-autosplit.tar.gz"' % ver in source("onekey-install.sh"))
    expect("install.sh 的离线包名已改号",
           "mybooks-image-%s-full-autosplit.tar.gz" % ver in source("deploy/mybooks-mynexus-stack/install.sh"))
    expect("活动引用里无 build.11 镜像包名残留",
           "mybooks-image-4.7.0-build.11-full-autosplit.tar.gz" not in
           (source("deploy/mybooks-mynexus-stack/install.sh") + source("onekey-install.sh")))
else:
    print("  SKIP  仓库布局引用检查（镜像内不含 Dockerfile/deploy/，由 NAS 宿主机侧校验）")

print(f"\nALL {OK} CHECKS PASSED  (repo={REPO})")
sys.exit(0)
