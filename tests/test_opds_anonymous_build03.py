#!/usr/bin/env python3
# -*- coding: UTF-8 -*-
"""build.03：OPDS 匿名开关接线 + 封面 401 Basic 挑战回归测试。

跟随上游 mybooks 4.8.0 tag 之后修正：
- ours 早前导出漏掉了上游 4.8.0 tag 就有的两处匿名接线，导致管理员勾选
  「OPDS 不需登录」（OPDS_ALLOW_ANONYMOUS）实为死开关；本轮接通。
- 0e4cb7c8：OPDS feed 封面/缩略图（from=opds）回 401 补 Basic 挑战，
  让阅读器用订阅账号自动补图；普通 /get/* 不能有挑战（否则网页 <img> 弹登录框）。
- 3713a083：Reader 密码支持 bcrypt 哈希，旧 sha256 完全兼容。
"""
import unittest
import hashlib
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

from tornado import web

from webserver.handlers import base as base_module
from webserver.handlers.base import CONF, BaseHandler


def _bare_handler(path="/api/index", uri=None, args=None):
    """跳过 RequestHandler.__init__，只装配门禁/认证分支用到的东西。"""
    args = args or {}
    h = BaseHandler.__new__(BaseHandler)
    h.request = SimpleNamespace(path=path, uri=uri or path)
    h.current_user = None
    h.written = []
    h.status = None
    h.headers = {}
    h._login_via_token = False
    h.write = lambda data: h.written.append(data)
    h.set_status = lambda code: setattr(h, "status", code)
    h.set_header = lambda k, v: h.headers.__setitem__(k, v)
    h.redirect = lambda url, **kw: setattr(h, "status", kw.get("status", 302))
    h.get_argument = lambda name, default=None: args.get(name, default)
    h.get_secure_cookie = lambda name: None
    return h


class _PatchConf:
    """临时改 CONF 的若干键，退出时恢复。"""

    def __init__(self, **kv):
        self.kv = kv

    def __enter__(self):
        self.old = {k: CONF.get(k) for k in self.kv}
        CONF.update(self.kv)
        return self

    def __exit__(self, *a):
        for k, v in self.old.items():
            if v is None:
                CONF.pop(k, None)
            else:
                CONF[k] = v


class TestOpdsAnonymousGate(unittest.TestCase):
    """base.py should_be_logged_in 的 OPDS 匿名分支。"""

    def _call(self, h):
        # 屏蔽分享授权查询（测试不构造 DB）
        h.share_grant_allows_path = lambda path: False
        return h.should_be_logged_in()

    def test_anonymous_on_allows_opds_cover(self):
        with _PatchConf(REQUIRE_LOGIN=True), \
             mock.patch.object(base_module.modules_module, "opds_anonymous_allowed", return_value=True):
            h = _bare_handler("/get/thumb_240_320/12.jpg", args={"from": "opds"})
            # 放行时返回 False（不拦）
            self.assertIs(self._call(h), False)
            self.assertIsNone(h.headers.get("WWW-Authenticate"))

    def test_anonymous_on_allows_opds_catalog(self):
        with _PatchConf(REQUIRE_LOGIN=True), \
             mock.patch.object(base_module.modules_module, "opds_anonymous_allowed", return_value=True):
            for path in ("/opds", "/opds2/nav/abcd"):
                h = _bare_handler(path)
                self.assertIs(self._call(h), False, path)

    def test_anonymous_off_cover_gets_basic_challenge(self):
        with _PatchConf(REQUIRE_LOGIN=True), \
             mock.patch.object(base_module.modules_module, "opds_anonymous_allowed", return_value=False):
            h = _bare_handler("/get/thumb_240_320/12.jpg", args={"from": "opds"})
            with self.assertRaises(web.Finish):
                self._call(h)
            self.assertEqual(h.status, 401)
            self.assertTrue(h.headers.get("WWW-Authenticate", "").startswith("Basic "))

    def test_plain_cover_has_no_challenge(self):
        """网页 <img> 的普通封面请求不能带挑战，否则浏览器弹登录框。"""
        with _PatchConf(REQUIRE_LOGIN=True), \
             mock.patch.object(base_module.modules_module, "opds_anonymous_allowed", return_value=False):
            h = _bare_handler("/get/thumb_240_320/12.jpg")
            with self.assertRaises(web.Finish):
                self._call(h)
            self.assertEqual(h.status, 401)
            self.assertIsNone(h.headers.get("WWW-Authenticate"))

    def test_non_cover_get_not_affected_by_from_opds(self):
        """from=opds 只对封面白名单开口子；正文解包等仍是普通 401 无挑战。"""
        with _PatchConf(REQUIRE_LOGIN=True), \
             mock.patch.object(base_module.modules_module, "opds_anonymous_allowed", return_value=True):
            h = _bare_handler("/get/extract/12/ch1.xhtml", args={"from": "opds"})
            with self.assertRaises(web.Finish):
                self._call(h)
            self.assertEqual(h.status, 401)
            self.assertIsNone(h.headers.get("WWW-Authenticate"))


class TestOpdsCheckEnabledContract(unittest.TestCase):
    """opds.py check_opds_enabled 的匿名接线（AST 契约，避免 calibre import 依赖）。"""

    def test_opds_check_uses_anonymous_switch(self):
        import ast
        src = Path(__file__).resolve().parent.parent / "webserver/handlers/opds.py"
        tree = ast.parse(src.read_text(encoding="utf-8"))
        # 找到 check_opds_enabled 函数体
        fn = None
        for node in ast.walk(tree):
            if isinstance(node, ast.FunctionDef) and node.name == "check_opds_enabled":
                fn = node
                break
        self.assertIsNotNone(fn)
        text = ast.get_source_segment(src.read_text(encoding="utf-8"), fn) or ""
        self.assertIn("opds_anonymous_allowed", text)
        self.assertIn("ENABLE_OPDS_AUTH", text)

    def test_opds_has_modules_import(self):
        src = (Path(__file__).resolve().parent.parent / "webserver/handlers/opds.py").read_text(encoding="utf-8")
        self.assertIn("from webserver.base import modules as modules_module", src)


class TestBcryptCompat(unittest.TestCase):
    """models.py bcrypt 兼容（3713a083）。用轻量 fake 调未绑定方法，绕开 SQLAlchemy descriptor。"""

    def test_bcrypt_hash_verified(self):
        import bcrypt
        from webserver.models import Reader
        r = SimpleNamespace(
            id=1, salt="__bcrypt__",
            password=bcrypt.hashpw(b"secret", bcrypt.gensalt()).decode("utf-8"),
        )
        self.assertEqual(Reader.get_secure_password(r, "secret"), r.password)
        self.assertEqual(Reader.get_secure_password(r, "wrong"), "")

    def test_legacy_sha256_still_works(self):
        import hashlib
        from webserver.models import Reader
        salt = "somesalt"
        p1 = hashlib.sha256(b"secret").hexdigest()
        r = SimpleNamespace(id=1, salt=salt,
                            password=hashlib.sha256((salt + p1).encode("utf-8")).hexdigest())
        self.assertEqual(Reader.get_secure_password(r, "secret"), r.password)

    def test_bcrypt_active_code_no_legacy_salting(self):
        import datetime
        from webserver.models import Reader
        r = SimpleNamespace(salt="__bcrypt__", create_time=datetime.datetime(2026, 1, 1))
        code = Reader.get_active_code(r)
        # 不应抛异常，且是纯 sha256(create_time)（空 salt）
        p1 = hashlib.sha256(b"2026-01-01 00:00:00").hexdigest()
        self.assertEqual(code, hashlib.sha256(p1.encode("utf-8")).hexdigest())


if __name__ == "__main__":
    unittest.main(verbosity=2)
