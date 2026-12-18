# -*- coding: utf-8 -*-
"""ebook-convert 失败详情暴露（跟随上游 18baeae0）回归测试。

standalone：不导入 webserver.services.converter（那需要 sqlalchemy），
改用 AST 断言 + threading.local 语义验证，确保改动结构不被回退。
同时验证失败详情的线程隔离与 fallback 读取语义。

Usage: python tests/test_convert_error_detail.py   (or pytest tests/)
"""

import ast
import os
import sys
import threading

_HERE = os.path.dirname(os.path.abspath(__file__))
_ROOT = os.path.abspath(os.path.join(_HERE, ".."))
CONVERTER = os.path.join(_ROOT, "webserver", "services", "converter.py")

with open(CONVERTER, encoding="utf-8") as f:
    SRC = f.read()
TREE = ast.parse(SRC)


def _fn(name):
    return next(n for n in ast.walk(TREE)
                if isinstance(n, ast.FunctionDef) and n.name == name)


def _seg(name):
    return ast.get_source_segment(SRC, _fn(name))


def test_thread_local_error_isolation():
    """错误详情按线程隔离：工作线程的写入不影响主线程。"""
    errors = threading.local()
    errors.value = "main"
    seen = {}

    def worker(v):
        errors.value = v
        seen["t"] = errors.value

    t = threading.Thread(target=worker, args=("worker",))
    t.start()
    t.join()
    assert seen["t"] == "worker"
    assert errors.value == "main"


def test_error_fallback_read():
    """错误详情为空时 fallback 到「未知错误」，与 convert_and_save 口径一致。"""
    errors = threading.local()
    errors.value = ""
    assert (getattr(errors, "value", "") or "未知错误") == "未知错误"
    errors.value = "SIMULATED_FAILURE"
    assert (getattr(errors, "value", "") or "未知错误") == "SIMULATED_FAILURE"


def test_module_has_thread_local_error_store():
    """模块级必须定义 _CONVERT_ERRORS = threading.local()。"""
    assert "import threading" in SRC
    assigns = [n for n in TREE.body if isinstance(n, ast.Assign)
               and any(isinstance(t, ast.Name) and t.id == "_CONVERT_ERRORS"
                       for t in n.targets)]
    assert assigns, "缺少 _CONVERT_ERRORS 定义"
    assert isinstance(assigns[0].value, ast.Call)
    assert getattr(assigns[0].value.func, "attr", "") == "local"


def test_do_ebook_convert_writes_stderr_and_error_detail():
    """do_ebook_convert：stderr 写日志、超时/失败写详情、保留 kill 收尸与空输出判定。"""
    seg = _seg("do_ebook_convert")
    for needle in (
        "[stderr]",                      # stderr 写入 progress log
        'errors="replace"',              # 解码兜底，避免乱码崩写
        "_CONVERT_ERRORS.value",         # 错误详情按线程隔离写入
        "getsize(new_path) <= 0",        # 空输出判定
        "p.wait(timeout=30)",            # kill 后收尸（ours 自有逻辑保留）
    ):
        assert needle in seg, "do_ebook_convert 缺少: %s" % needle


def test_convert_and_save_exposes_error_to_task_and_user():
    """convert_and_save：失败详情写进任务状态与用户消息，成功仍走原逻辑。"""
    seg = _seg("convert_and_save")
    for needle in (
        "os.remove(new_path)",                       # 转换前清旧输出
        "except Exception as exc",                   # 异常兜底
        "complete_task(task.id, error_message=error)",  # 失败详情进任务状态
        "error[-500:]",                              # 用户消息带详情
        "epub_font_fix",                             # ours 坏字体清理逻辑保留
    ):
        assert needle in seg, "convert_and_save 缺少: %s" % needle


if __name__ == "__main__":
    failures = 0
    tests = [v for k, v in sorted(globals().items())
             if k.startswith("test_") and callable(v)]
    for t in tests:
        try:
            t()
            print("PASS  %s" % t.__name__)
        except Exception as err:
            failures += 1
            import traceback
            print("FAIL  %s: %s" % (t.__name__, err))
            traceback.print_exc()
    print("\n%d/%d tests passed" % (len(tests) - failures, len(tests)))
    sys.exit(1 if failures else 0)
