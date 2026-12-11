#!/usr/bin/env node
/**
 * 合并后符号完整性守卫（跟随上游专用）
 * ====================================
 *
 * 为什么需要它
 * ------------
 * 4.8.0 跟随上游时发生过一次典型事故：`settings.vue` 的 `saveSettings()` 里
 * 读 `this.scanIgnoreDirProblems.invalid.length`，但这个 computed 的定义在
 * 三方合并的冲突块里被 ours 覆盖丢了。结果：
 *
 *   - 语法合法（eslint / nuxt build 全过）
 *   - 上游那份文件本身是自洽的（定义和引用都在）
 *   - 合并前的 ours 根本没有这个符号（所以 before/after 对比抓不到）
 *   - 只有运行时点保存才抛 TypeError —— 表现为「点了完全没反应」
 *
 * 根因是「上游新版里成对出现的定义+引用，合并后只剩引用」。本工具专门抓这类
 * 跨块不一致：对三方合并涉及的 Vue 组件，用 Babel AST 提取 `this.X` 引用集合
 * 与 data/computed/methods/props 定义集合，做如下判定：
 *
 *   ERROR  merged 引用了 S 但 merged 没有定义 S，且 S 在 base/ours/theirs
 *          任一输入版本里有定义  →  合并把定义弄丢了，引用还在（阻断合并）
 *   WARN   merged 引用了 S 但任何版本都没有定义 S  →  可能动态挂载，人工确认
 *
 * 只读：本工具从不修改任何文件，只输出报告并以退出码表达结论。
 *
 * 用法
 * ----
 * # 集成时（git 模式）：从上游 repo 取 base/theirs，从本仓库取 ours(before ref)
 * node scripts/upstream/verify-merge.mjs \
 *     --upstream-dir /tmp/mybooks-upstream --base 4.7.0 --target 4.8.0 \
 *     --before ae9416d --out /tmp/verify-merge.json
 *
 * # 测试/离线（目录模式）：四个 role 各指一个仓库根，相对路径一致
 * node scripts/upstream/verify-merge.mjs \
 *     --dir merged=../merge-resolved --dir theirs=. \
 *     --path app/src/pages/admin/settings.vue
 *
 * 退出码：0=通过（可含 WARN）  1=有 ERROR 或 --strict 下有 WARN  2=工具自身出错
 */

import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, '../..');

// app/node_modules 里有 @babel/parser；createRequire 从 app/package.json 出发
// 才能解析到它（脚本自身在 scripts/upstream/，普通 import 找不到）。
let parse;
try {
  const require = createRequire(path.join(REPO_ROOT, 'app/package.json'));
  parse = require('@babel/parser').parse;
} catch (e) {
  console.error('无法加载 @babel/parser（需要 app/node_modules）：' + e.message);
  process.exit(2);
}

const GLOBAL_PREFIXES = ['$', '_']; // Vue 全局/内部属性，不算未定义
const DEF_SECTIONS = new Set(['data', 'computed', 'methods', 'props', 'inject']);

// ---------------------------------------------------------------- 参数解析

function parseArgs(argv) {
  const o = {
    dirs: {},          // role -> root path
    upstreamDir: '',
    base: '',
    target: '',
    before: '',
    paths: [],
    out: '',
    strict: false,
    baseline: '',
    updateBaseline: '',
    mergedRoot: REPO_ROOT,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const val = () => {
      if (i + 1 >= argv.length) throw new Error(a + ' 缺少参数值');
      return argv[++i];
    };
    if (a === '--strict') o.strict = true;
    else if (a === '--upstream-dir') o.upstreamDir = val();
    else if (a === '--base') o.base = val();
    else if (a === '--target') o.target = val();
    else if (a === '--before') o.before = val();
    else if (a === '--path') o.paths.push(val());
    else if (a === '--out') o.out = val();
    else if (a === '--merged-root') o.mergedRoot = path.resolve(val());
    else if (a === '--baseline') o.baseline = val();
    else if (a === '--update-baseline') o.updateBaseline = val();
    else if (a.startsWith('--dir=')) {
      const s = a.slice(6);
      const eq = s.indexOf('=');
      if (eq < 1) throw new Error('--dir 格式应为 role=path，收到：' + a);
      o.dirs[s.slice(0, eq)] = path.resolve(s.slice(eq + 1));
    } else if (a === '--dir') {
      const s = val();
      const eq = s.indexOf('=');
      if (eq < 1) throw new Error('--dir 格式应为 role=path，收到：' + s);
      o.dirs[s.slice(0, eq)] = path.resolve(s.slice(eq + 1));
    } else throw new Error('未知参数：' + a);
  }
  return o;
}

// ---------------------------------------------------------------- AST 工具

function traverse(node, cb) {
  if (!node || typeof node !== 'object') return;
  if (Array.isArray(node)) {
    for (const x of node) traverse(x, cb);
    return;
  }
  if (typeof node.type === 'string') cb(node);
  for (const [k, v] of Object.entries(node)) {
    if (k === 'type' || k === 'loc' || k === 'start' || k === 'end' ||
        k === 'extra' || k === 'leadingComments' || k === 'trailingComments' ||
        k === 'innerComments' || k === 'comments') continue;
    if (v && typeof v === 'object') traverse(v, cb);
  }
}

function keyName(keyNode, prop) {
  if (!keyNode) {
    // ObjectMethod 没有 key 字段以外的形式极少见，兜底取 prop.key
    keyNode = prop && prop.key;
  }
  if (!keyNode) return null;
  if (keyNode.type === 'Identifier') return keyNode.name;
  if (keyNode.type === 'StringLiteral') return keyNode.value;
  if (keyNode.type === 'NumericLiteral') return String(keyNode.value);
  return null; // 计算属性 key，保守跳过
}

/** 从 data 函数体里找 return 的对象字面量（只认顶层第一个） */
function findReturnObject(fn) {
  let found = null;
  traverse(fn.body, (n) => {
    if (found) return;
    if (n.type === 'ReturnStatement' && n.argument && n.argument.type === 'ObjectExpression') {
      found = n.argument;
    }
  });
  return found;
}

/** 从 Vue SFC 里取 script 内容及起始行偏移（报告要显示文件真实行号） */
function extractScript(vueText) {
  const m = vueText.match(/<script\b[^>]*>([\s\S]*?)<\/script>/i);
  if (!m) return { text: '', offset: 0 };
  const openEnd = m.index + m[0].length - m[1].length;
  // m[1] 以 <script> 后的换行开头，Babel 会把它算作第 1 行；再减 1 对齐文件行号
  const offset = vueText.slice(0, openEnd).split('\n').length - 2;
  return { text: m[1], offset };
}

/**
 * 解析一个 Vue 文件，返回 { defs:Set<string>, refs:Map<string, number[]> }
 * defs  —— data/computed/methods/props/inject 的顶层键
 * refs  —— `this.X` / `this['X']` 的引用（含行号，便于报告定位）
 */
function analyzeVue(vueText) {
  const defs = new Set();
  const refs = new Map();
  const { text: script, offset: lineOffset } = extractScript(vueText);
  if (!script.trim()) return { defs, refs };

  let ast;
  try {
    ast = parse(script, {
      sourceType: 'module',
      errorRecovery: true,
      plugins: ['objectRestSpread', 'optionalChaining', 'nullishCoalescingOperator',
                'classProperties', 'dynamicImport', 'jsx'],
    });
  } catch (e) {
    throw new Error('Babel 解析失败：' + e.message);
  }

  // 1) export default 对象里的定义
  let defaultObj = null;
  traverse(ast, (n) => {
    if (n.type === 'ExportDefaultDeclaration' && n.declaration &&
        n.declaration.type === 'ObjectExpression') defaultObj = n.declaration;
  });
  if (defaultObj) {
    for (const prop of defaultObj.properties) {
      if (prop.type !== 'ObjectProperty' && prop.type !== 'ObjectMethod') continue;
      const section = keyName(prop.key, prop);
      if (!section || !DEF_SECTIONS.has(section)) continue;

      // data() {...} 是 ObjectMethod（函数体在 prop.body），
      // data: () => ({...}) / data: function(){...} 是 ObjectProperty（在 prop.value）
      let obj = prop.type === 'ObjectMethod' ? prop : prop.value;
      if (section === 'data' && obj &&
          (obj.type === 'ObjectMethod' || obj.type === 'FunctionExpression' ||
           obj.type === 'ArrowFunctionExpression')) {
        // data: () => ({...}) 隐式返回；data() { return {...} } 显式返回
        obj = (obj.body && obj.body.type === 'ObjectExpression')
          ? obj.body : findReturnObject(obj);
      }
      if (!obj || obj.type !== 'ObjectExpression') continue;
      for (const p of obj.properties) {
        const k = keyName(p.key, p);
        if (k) defs.add(k);
      }
    }
  }

  // 2) 全脚本范围内的 this.X 引用
  traverse(ast, (n) => {
    if (n.type !== 'MemberExpression' || !n.object ||
        n.object.type !== 'ThisExpression') return;
    let name = null;
    if (!n.computed && n.property && n.property.type === 'Identifier') {
      name = n.property.name;
    } else if (n.computed && n.property && n.property.type === 'StringLiteral') {
      name = n.property.value;
    }
    if (!name) return;
    if (GLOBAL_PREFIXES.some((p) => name.startsWith(p))) return; // $t / _data 等
    if (!refs.has(name)) refs.set(name, []);
    const line = lineOffset + (n.loc && n.loc.start ? n.loc.start.line : 0);
    refs.get(name).push(line);
  });

  // 3) 模板里的裸标识符引用（v-for / :prop / {{ }}）—— Vue 模板里 this. 是省略的，
  //    只扫 script 会漏掉这类依赖（实际踩过：convertSourceFormats 只在模板出现）。
  //    模板引用单独放 templateRefs：即便命中也不当 ERROR，只作 WARN 提示人工确认，
  //    因为模板里大量局部变量 / 过滤器 / 全局组件名会误报。
  const templateRefs = new Set();
  const tplMatch = vueText.match(/<template\b[^>]*>([\s\S]*?)<\/template>/i);
  if (tplMatch) {
    const tpl = tplMatch[1];
    // v-for="x in someExpr" / :disabled="call(...)" / {{ expr }} 里出现的可疑标识符
    const patterns = [
      /\bin\s+([A-Za-z_$][\w$]*)/g,
      /:\s*[\w.-]+\s*=\s*"([A-Za-z_$][\w$]*)/g,
      /\{\{\s*([A-Za-z_$][\w$]*)/g,
    ];
    for (const re of patterns) {
      let m;
      while ((m = re.exec(tpl))) {
        const name = m[1];
        if (GLOBAL_PREFIXES.some((p) => name.startsWith(p))) continue;
        templateRefs.add(name);
      }
    }
  }

  return { defs, refs, templateRefs };
}

// ---------------------------------------------------------------- 取文件

function gitShow(repo, ref, rel) {
  const r = spawnSync('git', ['-C', repo, 'show', ref + ':' + rel], {
    encoding: 'utf8', maxBuffer: 64 * 1024 * 1024,
  });
  return r.status === 0 ? r.stdout : null;
}

function readRel(root, rel) {
  if (!root) return null;
  const p = path.join(root, rel);
  if (!fs.existsSync(p)) return null;
  return fs.readFileSync(p, 'utf8');
}

function collectPaths(args) {
  if (args.paths.length) return args.paths;
  if (!args.upstreamDir || !args.base || !args.target) return [];
  const r = spawnSync('git', ['-C', args.upstreamDir, 'diff', '--name-only',
                              args.base + '..' + args.target], {
    encoding: 'utf8', maxBuffer: 32 * 1024 * 1024,
  });
  if (r.status !== 0) throw new Error('取上游变更文件失败：' + r.stderr.trim());
  return r.stdout.split('\n').filter((x) => x.endsWith('.vue'));
}

// ---------------------------------------------------------------- 主逻辑

function main() {
  let args;
  try {
    args = parseArgs(process.argv.slice(2));
  } catch (e) {
    console.error('参数错误：' + e.message);
    process.exit(2);
  }

  const files = collectPaths(args);
  const report = {
    generated_at: new Date().toISOString(),
    mode: args.upstreamDir ? 'git' : 'dir',
    files_checked: 0,
    files_skipped: [],
    errors: [],
    warnings: [],
  };

  for (const rel of files) {
    const versions = {};
    if (args.upstreamDir) {
      versions.base = gitShow(args.upstreamDir, args.base, rel);
      versions.theirs = gitShow(args.upstreamDir, args.target, rel);
      versions.ours = args.before ? gitShow(REPO_ROOT, args.before, rel) : null;
      versions.merged = readRel(args.mergedRoot, rel);
    } else {
      for (const role of ['base', 'ours', 'theirs', 'merged']) {
        versions[role] = readRel(args.dirs[role], rel);
      }
    }
    if (versions.merged === null) {
      report.files_skipped.push({ path: rel, reason: 'merged 文件不存在' });
      continue;
    }
    report.files_checked++;

    let merged;
    try {
      merged = analyzeVue(versions.merged);
    } catch (e) {
      report.errors.push({ path: rel, symbol: '*', kind: 'parse_error', detail: e.message });
      continue;
    }

    // 输入版本里定义过的符号（合并前存在过的所有定义）
    const inputDefs = new Set();
    const defSource = new Map();
    for (const role of ['base', 'ours', 'theirs']) {
      const text = versions[role];
      if (!text) continue;
      let parsed;
      try {
        parsed = analyzeVue(text);
      } catch (e) {
        report.warnings.push({ path: rel, symbol: '*', kind: 'input_parse_error',
                               detail: role + ': ' + e.message });
        continue;
      }
      for (const d of parsed.defs) {
        inputDefs.add(d);
        if (!defSource.has(d)) defSource.set(d, role);
      }
    }

    for (const [sym, lines] of merged.refs) {
      if (merged.defs.has(sym)) continue; // 定义+引用都在，正常
      const where = '第 ' + lines.slice(0, 3).join('/') + ' 行';
      if (inputDefs.has(sym)) {
        report.errors.push({
          path: rel,
          symbol: sym,
          kind: 'definition_lost',
          where,
          defined_in: defSource.get(sym),
          detail: '合并后仍引用 this.' + sym + '（' + where + '），但定义丢失；' +
                  '该定义在输入版本 ' + defSource.get(sym) + ' 中存在 —— 典型的三方合并跨块不一致',
        });
      } else {
        report.warnings.push({
          path: rel,
          symbol: sym,
          kind: 'undefined_reference',
          where,
          detail: '引用 this.' + sym + '（' + where + '）但所有版本均无本地定义；' +
                  '可能是 mixin / 动态挂载，请人工确认',
        });
      }
    }

    // 模板裸标识符：只扫 <template> 无法用 AST 精确判定，命中「输入版本有定义、
    // 合并后丢失」时给 WARN（模板盲区提示）；不升 ERROR 以免局部变量误报阻断合并。
    for (const sym of merged.templateRefs) {
      if (merged.defs.has(sym)) continue;
      if (!inputDefs.has(sym)) continue;
      // 已经作为 this.X 报过 ERROR 的不要重复报
      if (report.errors.some((e) => e.path === rel && e.symbol === sym)) continue;
      if (report.warnings.some((w) => w.path === rel && w.symbol === sym &&
                               w.kind === 'template_definition_lost')) continue;
      report.warnings.push({
        path: rel,
        symbol: sym,
        kind: 'template_definition_lost',
        defined_in: defSource.get(sym),
        detail: '<template> 里引用了 ' + sym + ' 但合并后无定义；该定义在输入版本 ' +
                defSource.get(sym) + ' 中存在。模板引用不走 this.，请人工确认是否也被合并丢失',
      });
    }
  }

  // baseline：把已知遗留问题隔离，只让「本轮新增」阻断合并。
  // 没有它的话，老问题会每轮都报一遍，很快大家就对 ERROR 麻木了。
  const itemKey = (x) => [x.path, x.symbol, x.kind].join('|');
  if (args.updateBaseline) {
    const target = path.resolve(args.updateBaseline);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, JSON.stringify({
      note: '已知遗留符号问题；每轮集成只需处理 baseline 之外的新增项',
      generated_at: new Date().toISOString(),
      errors: report.errors,
      warnings: report.warnings,
    }, null, 2), 'utf8');
    console.log('baseline 已写入：' + target + '（' +
                report.errors.length + ' errors / ' + report.warnings.length + ' warnings）');
  }
  if (args.baseline && fs.existsSync(args.baseline)) {
    const b = JSON.parse(fs.readFileSync(args.baseline, 'utf8'));
    const knownKeys = new Set([...(b.errors || []), ...(b.warnings || [])].map(itemKey));
    report.known_count = 0;
    for (const list of ['errors', 'warnings']) {
      const kept = [];
      for (const item of report[list]) {
        if (knownKeys.has(itemKey(item))) report.known_count++;
        else kept.push(item);
      }
      report[list] = kept;
    }
  }

  // 输出
  console.log('合并后符号完整性守卫');
  console.log('  模式       : ' + report.mode);
  console.log('  检查 Vue   : ' + report.files_checked + ' 个');
  console.log('  跳过       : ' + report.files_skipped.length + ' 个');
  if (report.known_count) console.log('  已知遗留   : ' + report.known_count + ' 个（baseline 已豁免）');
  console.log('  ERROR      : ' + report.errors.length);
  console.log('  WARN       : ' + report.warnings.length);
  if (report.errors.length) {
    console.log('\n[ERROR] 定义丢失（合并必须修正后才能应用）:');
    for (const e of report.errors) {
      console.log('  ✗ ' + e.path + ' :: ' + e.symbol + ' — ' + e.detail);
    }
  }
  if (report.warnings.length) {
    console.log('\n[WARN] 未定义引用（人工确认是否为动态挂载）:');
    for (const w of report.warnings.slice(0, 40)) {
      console.log('  ! ' + w.path + ' :: ' + w.symbol + ' — ' + w.detail);
    }
    if (report.warnings.length > 40) console.log('  ... 另有 ' + (report.warnings.length - 40) + ' 条，见 JSON 报告');
  }
  if (!report.errors.length && !report.warnings.length) console.log('\n✓ 未发现符号定义/引用不一致');

  if (args.out) {
    fs.mkdirSync(path.dirname(path.resolve(args.out)), { recursive: true });
    fs.writeFileSync(args.out, JSON.stringify(report, null, 2), 'utf8');
    console.log('\nJSON 报告：' + args.out);
  }

  if (report.errors.length) process.exit(1);
  if (args.strict && report.warnings.length) process.exit(1);
  process.exit(0);
}

main();
