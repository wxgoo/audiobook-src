#!/usr/bin/env python3
# -*- coding: UTF-8 -*-
"""跟随 talebook v26.12.04 / TB-527（4183c490）：邀请凭证版本轮换回归测试。

升级前签发的纯时间戳 invited cookie 视为「版本为空」；管理员重新开启邀请模式
或更换访问码后轮换 INVITE_GRANT_VERSION，此前签发的凭证一律失效。
"""
import time
import unittest
from unittest import mock

from webserver.base.setting_saver import (
    PERSISTABLE_KEYS,
    rotate_invite_grant_version,
)
from webserver.handlers import base as base_module


class _FakeHandler:
    """只实现 invited cookie 读写，避免实例化完整的 Tornado handler。"""

    def __init__(self, cookie=None):
        self.cookie = cookie
        self.written = None

    def set_secure_cookie(self, name, value, **kw):
        self.written = (name, value)

    def get_secure_cookie(self, name, **kw):
        if self.cookie is None:
            return None
        return self.cookie.encode("utf-8")


def _check(conf, cookie):
    handler = _FakeHandler(cookie)
    with mock.patch.object(base_module, "CONF", conf):
        return base_module.BaseHandler.invited_code_is_ok(handler)


def _issue(conf):
    handler = _FakeHandler()
    with mock.patch.object(base_module, "CONF", conf):
        base_module.BaseHandler.mark_invited(handler)
    return handler.written[1]


class TestGrantRotation(unittest.TestCase):
    """设置保存时的轮换判定（不落盘）。"""

    def rotate(self, conf, args):
        return dict(rotate_invite_grant_version(dict(args), conf))

    def test_key_is_persistable(self):
        # 不在 PERSISTABLE_KEYS 会被 dumpfile() 整份覆盖抹掉，重启后轮换失效
        self.assertIn("INVITE_GRANT_VERSION", PERSISTABLE_KEYS)

    def test_turning_on_generates_version(self):
        out = self.rotate({"INVITE_MODE": False, "INVITE_CODE": "old"},
                          {"INVITE_MODE": True, "INVITE_CODE": "new"})
        self.assertTrue(out.get("INVITE_GRANT_VERSION"))

    def test_changing_code_generates_version(self):
        out = self.rotate({"INVITE_MODE": True, "INVITE_CODE": "old"},
                          {"INVITE_MODE": True, "INVITE_CODE": "new"})
        self.assertTrue(out.get("INVITE_GRANT_VERSION"))

    def test_unchanged_settings_do_not_rotate(self):
        out = self.rotate({"INVITE_MODE": True, "INVITE_CODE": "same"},
                          {"INVITE_MODE": True, "INVITE_CODE": "same"})
        self.assertNotIn("INVITE_GRANT_VERSION", out)

    def test_disabled_does_not_rotate(self):
        out = self.rotate({"INVITE_MODE": True, "INVITE_CODE": "old"},
                          {"INVITE_MODE": False})
        self.assertNotIn("INVITE_GRANT_VERSION", out)


class TestInvitedCookie(unittest.TestCase):
    def test_legacy_timestamp_cookie_still_valid_before_rotation(self):
        conf = {"INVITE_GRANT_VERSION": ""}
        legacy = str(int(time.time()))
        self.assertTrue(_check(conf, legacy))

    def test_legacy_cookie_rejected_after_rotation(self):
        legacy = str(int(time.time()))
        self.assertFalse(_check({"INVITE_GRANT_VERSION": "v1"}, legacy))

    def test_current_cookie_valid_then_rejected_on_next_rotation(self):
        conf = {"INVITE_GRANT_VERSION": "v1"}
        cookie = _issue(conf)
        self.assertEqual(cookie.split(":", 1)[1], "v1")
        self.assertTrue(_check(conf, cookie))
        self.assertFalse(_check({"INVITE_GRANT_VERSION": "v2"}, cookie))
        self.assertTrue(_check({"INVITE_GRANT_VERSION": "v2"}, _issue({"INVITE_GRANT_VERSION": "v2"})))

    def test_no_version_issues_plain_timestamp(self):
        self.assertTrue(_issue({"INVITE_GRANT_VERSION": ""}).isdecimal())

    def test_malformed_cookie_is_rejected_not_raised(self):
        for bad in ("not-a-number", ":", "123:", "123:v1:extra", ""):
            self.assertFalse(_check({"INVITE_GRANT_VERSION": "v1"}, bad), bad)

    def test_expired_cookie_is_rejected(self):
        conf = {"INVITE_GRANT_VERSION": "v1"}
        expired = "%d:v1" % (int(time.time()) - base_module.COOKIE_EXPIRE_SECONDS - 60)
        self.assertFalse(_check(conf, expired))


if __name__ == "__main__":
    unittest.main()
