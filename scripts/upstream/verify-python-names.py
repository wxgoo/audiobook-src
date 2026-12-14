#!/usr/bin/env python3
# -*- coding: UTF-8 -*-
"""合并后 Python 未定义名字守卫。

背景：4.8.0-build.06 之后的 admin.py 出现 ``NameError: feature_modules``——
上游用 ``from webserver.base import modules as feature_modules``，三方合并时
import 被 ours 的「直接导入具体符号」覆盖，但两处 ``feature_modules.X`` 业务
代码被自动合入，别名就此丢失。现有 verify-merge.mjs 只扫 Vue 的 this.X，
对 Python 的 import 丢失完全无感。

本工具用 AST 做两层检查：
  1) 单文件：全作用域 binding 集合 vs Name(Load) 引用，找未绑定名字（pyflakes 简化版）；
  2) 可选三方对比：若某名字在 base/theirs 有 import 而 merged 没有，判 ERROR
     （合并丢失）；所有版本都没有的判 WARN（可能是动态注入/内建误报）。

用法：
  python3 scripts/upstream/verify-python-names.py --root webserver
  python3 scripts/upstream/verify-python-names.py --root webserver \
      --upstream-dir ../upstream-mybooks --base 4.7.0 --target 4.8.0 \
      --baseline scripts/upstream/verify-python-names-baseline.json \
      --out /tmp/py-names.json
"""
import argparse
import ast
import builtins
import json
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]

# Python 隐式存在、但 AST 里看不到 binding 的名字
IMPLICIT = set(dir(builtins)) | {
    "__name__", "__file__", "__doc__", "__package__", "__builtins__",
    "__spec__", "__loader__", "__path__", "__all__", "__version__",
    "self", "cls", "super",
}


def _target_names(node):
    """提取赋值/for/with 等语句里的绑定目标名（递归）。"""
    out = set()
    if isinstance(node, ast.Name):
        out.add(node.id)
    elif isinstance(node, (ast.Tuple, ast.List)):
        for e in node.elts:
            out |= _target_names(e)
    elif isinstance(node, ast.Starred):
        out |= _target_names(node.value)
    return out


def collect(text):
    """返回 (bindings, loads, imports)，均为名字集合；loads 带行号。"""
    tree = ast.parse(text)
    bindings = set()
    imports = set()
    loads = {}

    class V(ast.NodeVisitor):
        def _bind_targets(self, node):
            bindings.update(_target_names(node))

        def visit_Import(self, node):
            for a in node.names:
                imports.add(a.asname or a.name.split(".")[0])
                bindings.add(a.asname or a.name.split(".")[0])

        def visit_ImportFrom(self, node):
            for a in node.names:
                if a.name == "*":
                    continue
                nm = a.asname or a.name
                imports.add(nm)
                bindings.add(nm)

        def visit_FunctionDef(self, node):
            bindings.add(node.name)
            args = node.args
            for a in (args.posonlyargs + args.args + args.kwonlyargs):
                bindings.add(a.arg)
            if args.vararg:
                bindings.add(args.vararg.arg)
            if args.kwarg:
                bindings.add(args.kwarg.arg)
            for d in args.defaults + [d for d in args.kw_defaults if d]:
                self.visit(d)
            for d in node.decorator_list:
                self.visit(d)
            if node.returns:
                self.visit(node.returns)
            for stmt in node.body:
                self.visit(stmt)

        visit_AsyncFunctionDef = visit_FunctionDef

        def visit_Lambda(self, node):
            args = node.args
            for a in (args.posonlyargs + args.args + args.kwonlyargs):
                bindings.add(a.arg)
            if args.vararg:
                bindings.add(args.vararg.arg)
            if args.kwarg:
                bindings.add(args.kwarg.arg)
            self.visit(node.body)

        def visit_ClassDef(self, node):
            bindings.add(node.name)
            for d in node.decorator_list:
                self.visit(d)
            for stmt in node.body:
                self.visit(stmt)

        def visit_Name(self, node):
            if isinstance(node.ctx, (ast.Store, ast.Del)):
                bindings.add(node.id)
            else:
                loads.setdefault(node.id, []).append(node.lineno)

        def visit_arg(self, node):
            bindings.add(node.arg)

        def visit_ExceptHandler(self, node):
            if node.name:
                bindings.add(node.name)
            self.generic_visit(node)

        def visit_Global(self, node):
            bindings.update(node.names)

        def visit_Nonlocal(self, node):
            bindings.update(node.names)

    V().visit(tree)
    return bindings, loads, imports


def undefined(bindings, loads):
    return {
        name: lines for name, lines in loads.items()
        if name not in bindings and name not in IMPLICIT
    }


def read_local(rel):
    p = REPO / rel
    return p.read_text(encoding="utf-8", errors="replace") if p.exists() else ""


# 由 main() 设置；允许测试用临时仓库根做隔离
REPO_ROOT = REPO
UPSTREAM_ARG = "../upstream-mybooks"


def read_upstream(tag, rel):
    r = subprocess.run(
        ["git", "-C", str(REPO_ROOT / UPSTREAM_ARG), "show", f"{tag}:{rel}"],
        capture_output=True, text=True, encoding="utf-8", errors="replace",
    )
    return r.stdout if r.returncode == 0 else ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default="webserver")
    ap.add_argument("--repo-root", default=str(REPO), help="仓库根，测试时可用临时目录")
    ap.add_argument("--upstream-dir")
    ap.add_argument("--base")
    ap.add_argument("--target")
    ap.add_argument("--baseline")
    ap.add_argument("--out", default="")
    ap.add_argument("--strict", action="store_true")
    args = ap.parse_args()

    global UPSTREAM_ARG, REPO_ROOT
    REPO_ROOT = Path(args.repo_root)
    UPSTREAM_ARG = args.upstream_dir or UPSTREAM_ARG

    root = REPO_ROOT / args.root
    files = sorted(root.rglob("*.py")) if root.is_dir() else [root]
    report = {
        "files_checked": 0,
        "parse_errors": [],
        "undefined": [],       # 单文件未定义名字（候选）
        "definition_lost": [], # 三方对比：上游有 import、merged 没有 → ERROR
        "unknown": [],         # 三方都无定义 → WARN
    }

    baseline = {"errors": [], "warnings": []}
    if args.baseline and Path(args.baseline).exists():
        baseline = json.loads(Path(args.baseline).read_text(encoding="utf-8"))
    known = set(baseline.get("errors", [])) | set(baseline.get("warnings", []))

    for p in files:
        rel = p.relative_to(REPO_ROOT).as_posix()
        try:
            text = p.read_text(encoding="utf-8", errors="replace")
            merged_b, merged_l, merged_i = collect(text)
        except SyntaxError as e:
            report["parse_errors"].append({"file": rel, "error": str(e)})
            continue
        report["files_checked"] += 1
        undef = undefined(merged_b, merged_l)

        # 三方对比用「全 binding 集合」而非仅 import：上游可能以函数参数、
        # 赋值目标等形式定义该名字（如 client=None / avoid_ids=frozenset()），
        # 只看 import 会把这类合并丢失误判成 WARN。
        base_b = theirs_b = set()
        if args.upstream_dir and args.base and args.target:
            for tag, slot in ((args.base, "b"), (args.target, "t")):
                t = read_upstream(tag, rel)
                if t.strip():
                    try:
                        b, _, _ = collect(t)
                    except SyntaxError:
                        b = set()
                    if slot == "b":
                        base_b = b
                    else:
                        theirs_b = b

        for name, lines in sorted(undef.items()):
            item = {
                "file": rel, "name": name, "lines": lines[:6],
                "in_base": name in base_b, "in_theirs": name in theirs_b,
            }
            if name in base_b or name in theirs_b:
                key = f"{rel}:{name}"
                item["known"] = key in known
                report["definition_lost"].append(item)
            else:
                report["unknown"].append(item)

    # 输出
    fresh_lost = [x for x in report["definition_lost"] if not x.get("known")]
    fresh_unknown = [x for x in report["unknown"]
                     if f"{x['file']}:{x['name']}" not in known]
    print("Python 未定义名字守卫")
    print(f"  扫描文件    : {report['files_checked']}")
    print(f"  解析失败    : {len(report['parse_errors'])}")
    print(f"  定义丢失    : {len(report['definition_lost'])}"
          f"（已知遗留 {len(report['definition_lost']) - len(fresh_lost)}，"
          f"新增 {len(fresh_lost)}）")
    print(f"  未知引用    : {len(fresh_unknown)}"
          f"（已豁免 {len(report['unknown']) - len(fresh_unknown)}）")
    for x in fresh_lost[:30]:
        src = "base" if x["in_base"] else ""
        src += "/" if x["in_base"] and x["in_theirs"] else ""
        src += "theirs" if x["in_theirs"] else ""
        print(f"  ERROR {x['file']}:{x['lines'][0]}  {x['name']}  (上游 {src} 有定义)")
    for x in fresh_unknown[:20]:
        print(f"  WARN  {x['file']}:{x['lines'][0]}  {x['name']}")

    if args.out:
        Path(args.out).write_text(
            json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"  报告写入    : {args.out}")

    if fresh_lost or report["parse_errors"]:
        return 1
    if args.strict and report["unknown"]:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
