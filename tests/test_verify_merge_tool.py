# -*- coding: UTF-8 -*-
"""合并后符号完整性守卫的回归测试。

把 4.8.0「系统设置保存无响应」事故的形态固化下来：上游有定义+引用、
合并后只剩引用 —— 语法合法、eslint/构建全过，只有 AST 级比对能发现。
"""
import json
import subprocess
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
GUARD = REPO / "scripts" / "upstream" / "verify-merge.mjs"
REL = "app/src/pages/demo.vue"

# 上游版本：computed 定义 probe，methods 里引用 this.probe —— 自洽
WITH_DEF = """<template><div>{{ probe }}</div></template>
<script>
export default {
  computed: {
    probe() { return 1; },
  },
  methods: {
    run() { return this.probe; },
  },
};
</script>
"""

# 事故形态：引用还在，定义被三方合并的冲突解决丢掉了
WITHOUT_DEF = """<template><div>{{ probe }}</div></template>
<script>
export default {
  methods: {
    run() { return this.probe; },
  },
};
</script>
"""

# data: () => ({...}) 形式也要能识别（settings.vue 用的就是这个写法）
ARROW_DATA = """<template><div/></template>
<script>
export default {
  data: () => ({
    probe: 1,
  }),
  methods: {
    run() { return this.probe; },
  },
};
</script>
"""


def write_roles(tmp_path, **contents):
    """每个 role 是一个仓库根，放同一相对路径的文件。"""
    roots = {}
    for role, text in contents.items():
        root = tmp_path / role
        p = root / REL
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text, encoding="utf-8")
        roots[role] = root
    return roots


def run_guard(roots, out=None, extra=None):
    cmd = ["node", str(GUARD)]
    for role, root in roots.items():
        cmd += ["--dir", "%s=%s" % (role, root)]
    cmd += ["--path", REL]
    if out:
        cmd += ["--out", str(out)]
    if extra:
        cmd += extra
    return subprocess.run(cmd, cwd=REPO, capture_output=True, text=True, encoding="utf-8")


def test_detects_definition_lost(tmp_path):
    """核心：合并后引用还在、定义丢了 → 必须 ERROR 阻断。"""
    roots = write_roles(tmp_path, theirs=WITH_DEF, merged=WITHOUT_DEF)
    out = tmp_path / "report.json"
    r = run_guard(roots, out=out)

    assert r.returncode == 1, r.stdout + r.stderr
    report = json.loads(out.read_text(encoding="utf-8"))
    hits = [e for e in report["errors"]
            if e["symbol"] == "probe" and e["kind"] == "definition_lost"]
    assert hits, report
    assert hits[0]["defined_in"] == "theirs"


def test_passes_when_definition_present(tmp_path):
    """修复后：定义+引用都在 → 必须通过。"""
    roots = write_roles(tmp_path, theirs=WITH_DEF, merged=WITH_DEF)
    out = tmp_path / "report.json"
    r = run_guard(roots, out=out)

    assert r.returncode == 0, r.stdout + r.stderr
    report = json.loads(out.read_text(encoding="utf-8"))
    assert report["errors"] == []
    assert all(e["symbol"] != "probe" for e in report["warnings"])


def test_arrow_function_data_is_recognized(tmp_path):
    """data: () => ({...}) 是本项目主要写法，不能漏检。"""
    roots = write_roles(tmp_path, theirs=ARROW_DATA, merged=ARROW_DATA)
    r = run_guard(roots)
    assert r.returncode == 0, r.stdout + r.stderr
    assert "probe" not in r.stdout


def test_baseline_exempts_known_issue(tmp_path):
    """已知遗留走 baseline 豁免，避免每轮都被老问题淹没。"""
    roots = write_roles(tmp_path, theirs=WITH_DEF, merged=WITHOUT_DEF)
    baseline = tmp_path / "baseline.json"

    # 先把当前问题写入 baseline
    r1 = run_guard(roots, extra=["--update-baseline", str(baseline)])
    assert r1.returncode == 1, r1.stdout + r1.stderr
    assert (tmp_path / "baseline.json").is_file()

    # 同样的输入，带 baseline 再跑 → 放行
    r2 = run_guard(roots, extra=["--baseline", str(baseline)])
    assert r2.returncode == 0, r2.stdout + r2.stderr
    assert "已知遗留" in r2.stdout


def test_new_issue_not_hidden_by_baseline(tmp_path):
    """baseline 只豁免已知项：换一个新符号仍必须阻断。"""
    roots = write_roles(tmp_path, theirs=WITH_DEF, merged=WITHOUT_DEF)
    baseline = tmp_path / "baseline.json"
    run_guard(roots, extra=["--update-baseline", str(baseline)])

    # 上游也定义这个新符号，才能构成「新增的定义丢失」；否则只是普通未定义引用
    other = WITHOUT_DEF.replace("this.probe", "this.brand_new_symbol")
    (roots["merged"] / REL).write_text(other, encoding="utf-8")
    upstream = WITH_DEF.replace("probe", "brand_new_symbol")
    (roots["theirs"] / REL).write_text(upstream, encoding="utf-8")
    r = run_guard(roots, extra=["--baseline", str(baseline)])
    assert r.returncode == 1, r.stdout + r.stderr
    assert "brand_new_symbol" in r.stdout


def test_template_only_reference_is_warned(tmp_path):
    """模板里的裸标识符（v-for / :prop / {{}}）不走 this.，丢了定义要给 WARN。"""
    base = """<template><div v-for="x in convertSourceFormats" :key="x">{{ convertSourceFormats }}</div></template>
<script>
export default {
  computed: {
    convertSourceFormats() { return ['epub']; },
  },
};
</script>
"""
    merged = """<template><div v-for="x in convertSourceFormats" :key="x">{{ convertSourceFormats }}</div></template>
<script>
export default {
  computed: {},
};
</script>
"""
    roots = write_roles(tmp_path, theirs=base, merged=merged)
    r = run_guard(roots)
    assert r.returncode == 0, r.stdout + r.stderr  # 模板盲区只 WARN，不阻断
    assert "template_definition_lost" in r.stdout or "convertSourceFormats" in r.stdout


def test_vue_globals_are_not_reported(tmp_path):
    """this.$t / this._data 是 Vue 全局/内部属性，不该误报。"""
    text = """<template><div/></template>
<script>
export default {
  methods: {
    run() { return this.$t('x') + this._data; },
  },
};
</script>
"""
    roots = write_roles(tmp_path, theirs=text, merged=text)
    r = run_guard(roots)
    assert r.returncode == 0, r.stdout + r.stderr
    assert "undefined_reference" not in r.stdout


if __name__ == "__main__":
    import pytest
    pytest.main([__file__, "-q"])
