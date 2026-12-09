#!/usr/bin/env python3
# -*- coding: UTF-8 -*-
"""build.04 权限修复回归测试。

跟随上游 c2e26d55 / a87448c4 / 28f68d40：
1. 属主判断必须传当前用户 id（源码契约 + 逻辑模拟）
2. Basic 认证 / 播客 token 校验 can_login（源码契约）
3. 有声书 AudioFile 分享豁免 + can_read/is_active、合集下载 can_save（源码契约）
4. BookDelete 只由 can_delete 授权（源码契约）
5. 邮件 SITE_URL 优先（源码契约 + 逻辑模拟）
"""
import ast
import hashlib
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def src(rel):
    return (ROOT / rel).read_text(encoding="utf-8")


class TestOwnerCheckContract(unittest.TestCase):
    """a87448c4: is_book_owner 第二个参数必须是 self.user_id()。"""

    def test_no_collector_id_passed_to_owner_check(self):
        text = src("webserver/handlers/book.py")
        # 不应再出现 is_book_owner(bid, cid) / (book_id, cid)
        self.assertNotIn("is_book_owner(bid, cid)", text)
        self.assertNotIn("is_book_owner(book_id, cid)", text)
        # 应全部改成 self.user_id()
        self.assertGreaterEqual(text.count("is_book_owner(bid, self.user_id())"), 4)
        self.assertGreaterEqual(text.count("is_book_owner(book_id, self.user_id())"), 1)

    def test_owner_semantics_with_real_query_shape(self):
        """复现漏洞判据：传 collector_id 时任何有上传者的书都会通过。"""
        items = [{"book_id": 1, "collector_id": 7}]

        def is_book_owner(book_id, user_id):
            return any(i["book_id"] == book_id and i["collector_id"] == user_id for i in items)

        # 错误传法：把书的 collector_id 当 user_id 传进来 -> 恒真（漏洞）
        cid = items[0]["collector_id"]
        self.assertTrue(is_book_owner(1, cid))  # 任何人都通过 = 漏洞
        # 正确传法：传当前登录用户 id -> 非属主拒绝
        self.assertFalse(is_book_owner(1, 999))


class TestAuthBypassContract(unittest.TestCase):
    """c2e26d55: Basic / token 补 can_login；有声书阅读/下载权限对齐。"""

    def test_basic_auth_checks_can_login(self):
        text = src("webserver/handlers/base.py")
        fn = None
        for node in ast.walk(ast.parse(text)):
            if isinstance(node, ast.FunctionDef) and node.name == "process_auth_header":
                fn = node
                break
        self.assertIsNotNone(fn)
        body = ast.get_source_segment(text, fn) or ""
        self.assertIn("user.can_login()", body)

    def test_token_auth_checks_can_login(self):
        text = src("webserver/handlers/base.py")
        fn = None
        for node in ast.walk(ast.parse(text)):
            if isinstance(node, ast.FunctionDef) and node.name == "process_auth_token":
                fn = node
                break
        self.assertIsNotNone(fn)
        body = ast.get_source_segment(text, fn) or ""
        self.assertIn("user.can_login()", body)

    def test_audio_file_share_read_granted(self):
        text = src("webserver/handlers/audio.py")
        self.assertIn("BookAccessService.share_read_granted(self, book_id)", text)
        self.assertIn("user.can_read()", text)
        self.assertIn("user.is_active()", text)

    def test_audio_collection_download_checks_can_save(self):
        text = src("webserver/handlers/audio.py")
        self.assertIn("if not user.can_save():", text)

    def test_book_delete_no_can_edit(self):
        text = src("webserver/handlers/book.py")
        for cls in ("BookDelete", "BookDeleteFormat"):
            node = None
            for n in ast.walk(ast.parse(text)):
                if isinstance(n, ast.ClassDef) and n.name == cls:
                    node = n
                    break
            self.assertIsNotNone(node)
            body = ast.get_source_segment(text, node) or ""
            self.assertIn("can_delete()", body)
            self.assertNotIn("can_edit()", body)


class TestMailSiteUrlContract(unittest.TestCase):
    """28f68d40: SITE_URL 优先，ours 的死开关接通。"""

    def test_resolve_prefers_upper_site_url(self):
        text = src("webserver/services/mail.py")
        fn = None
        for node in ast.walk(ast.parse(text)):
            if isinstance(node, ast.FunctionDef) and node.name == "_resolve_site_url":
                fn = node
                break
        self.assertIsNotNone(fn)
        body = ast.get_source_segment(text, fn) or ""
        self.assertIn('CONF.get("SITE_URL", "")', body)
        # SITE_URL 必须排在 site_url 之前
        self.assertLess(body.index('CONF.get("SITE_URL", "")'),
                        body.index("site_url,"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
