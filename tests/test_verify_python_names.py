# -*- coding: UTF-8 -*-
"""Python 未定义名字守卫的回归测试。

把 4.8.0-build.07 的 admin.py ``NameError: feature_modules`` 事故形态固化：
上游 import（或函数参数）被三方合并覆盖，使用处却合入进来，语法合法、
py_compile 通过，只有 AST 名字分析能发现。
"""
import json
import subprocess
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
GUARD = REPO / "scripts" / "upstream" / "verify-python-names.py"
UPSTREAM = str((REPO / ".." / "upstream-mybooks").resolve())
REL = "webserver/handlers/admin.py"

# 上游 4.7.0/4.8.0 都有 from webserver.base import modules as feature_modules
LOST_IMPORT = '''# merged：使用处合入、import 丢失
def save(args):
    for spec in feature_modules.MODULES.values():
        args.setdefault(spec["key"], 1)
'''
RESTORED = '''# fixed：import 补回
from webserver.base import modules as feature_modules

def save(args):
    for spec in feature_modules.MODULES.values():
        args.setdefault(spec["key"], 1)
'''

# 函数参数形态（book_ai_client.py 的 client）
LOST_PARAM = '''class C:
    def __init__(self):
        if client is not None:
            self.client = client
'''
RESTORED_PARAM = '''class C:
    def __init__(self, client=None):
        if client is not None:
            self.client = client
'''

# 所有版本都没有的名字 → WARN 而非 ERROR
UNKNOWN = '''def f():
    return totally_unknown_symbol
'''


def run_guard(merged_text, extra=None, rel=REL):
    """在临时仓库根里放一份 merged 文件，对真实 upstream 做三方比对。"""
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        p = Path(d) / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(merged_text, encoding="utf-8")
        cmd = [
            "python", str(GUARD),
            "--root", "webserver", "--repo-root", d,
            "--upstream-dir", UPSTREAM, "--base", "4.7.0", "--target", "4.8.0",
        ]
        if extra:
            cmd += extra
        return subprocess.run(cmd, capture_output=True, text=True,
                              encoding="utf-8", errors="replace")


def test_import_loss_is_error():
    r = run_guard(LOST_IMPORT)
    assert r.returncode == 1, r.stdout
    assert "feature_modules" in r.stdout and "ERROR" in r.stdout, r.stdout


def test_restored_import_passes():
    r = run_guard(RESTORED)
    assert r.returncode == 0, r.stdout
    assert "定义丢失    : 0" in r.stdout, r.stdout


CLIENT_REL = "webserver/assistant/book_ai_client.py"


def test_param_loss_is_error():
    r = run_guard(LOST_PARAM, rel=CLIENT_REL)
    assert r.returncode == 1, r.stdout
    assert "client" in r.stdout and "ERROR" in r.stdout, r.stdout


def test_restored_param_passes():
    r = run_guard(RESTORED_PARAM, rel=CLIENT_REL)
    assert r.returncode == 0, r.stdout


def test_unknown_name_is_warning_not_error():
    r = run_guard(UNKNOWN)
    assert r.returncode == 0, r.stdout
    assert "WARN" in r.stdout and "totally_unknown_symbol" in r.stdout, r.stdout


def test_baseline_exempts_known_error():
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        bp = Path(d) / "baseline.json"
        bp.write_text(json.dumps({"errors": [f"{REL}:feature_modules"]}),
                      encoding="utf-8")
        r = run_guard(LOST_IMPORT, extra=["--baseline", str(bp)])
        assert r.returncode == 0, r.stdout
        assert "已知遗留 1" in r.stdout, r.stdout


if __name__ == "__main__":
    import sys
    fns = [v for k, v in list(globals().items()) if k.startswith("test_")]
    ok = 0
    for fn in fns:
        try:
            fn()
            print("PASS", fn.__name__)
            ok += 1
        except Exception as e:
            print("FAIL", fn.__name__, repr(e))
    print("%d/%d" % (ok, len(fns)))
    sys.exit(0 if ok == len(fns) else 1)
