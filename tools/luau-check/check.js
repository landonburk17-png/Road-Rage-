// Luau check for cloud sessions (no Roblox Studio): parses every .luau file with tree-sitter-luau and
// reports (1) syntax errors, (2) identifiers that resolve to no local and aren't Roblox/Luau globals
// (typos, a local used above its declaration, names lost in a bad merge), and (3) emoji too new for
// Roblox to draw.
// It is NOT Studio's Script Analysis: no type checking. Still run /playtest in Studio.
//
// Setup once:  cd tools/luau-check && npm install --ignore-scripts
// Run:         node tools/luau-check/check.js src        (exit code 1 when anything is found)
const path = require('path')
const fs = require('fs')

const KNOWN = new Set(`game workspace script plugin shared _G Enum Instance Vector3 Vector2 Vector3int16 Vector2int16 CFrame
Color3 BrickColor UDim UDim2 Rect Region3 Ray RaycastParams OverlapParams PhysicalProperties NumberSequence
NumberSequenceKeypoint ColorSequence ColorSequenceKeypoint NumberRange TweenInfo Random DateTime Font Faces Axes
PathWaypoint Content SharedTable task math string table os utf8 bit32 buffer debug coroutine typeof type pairs ipairs
next select print warn error pcall xpcall tostring tonumber setmetatable getmetatable rawget rawset rawequal rawlen
require unpack assert tick time elapsedTime settings UserSettings newproxy gcinfo collectgarbage delay spawn wait
version DockWidgetPluginGuiInfo CatalogSearchParams`.split(/\s+/))


// Roblox draws emoji only up to Emoji 12.0 (2019). Newer ones render as nothing: in Studio on 2026-11-30
// the window button showed a bare arrow because 🪟 was blank (so were 🪞 🫡 🛞). These are the
// Emoji 13.0+ code points; most of U+1FA70-1FAFF is 13.0+, apart from the 12.0 ranges listed.
const EMOJI_12_IN_EXTENDED_A = [[0x1fa70, 0x1fa73], [0x1fa78, 0x1fa7a], [0x1fa80, 0x1fa82], [0x1fa90, 0x1fa95]]
const NEW_EMOJI_ELSEWHERE = new Set([0x1f6d6, 0x1f6d7, 0x1f6dc, 0x1f6dd, 0x1f6de, 0x1f6df, 0x1f6fb, 0x1f6fc, 0x1f7f0,
  0x1f90c, 0x1f972, 0x1f977, 0x1f978, 0x1f979, 0x1f9a3, 0x1f9a4, 0x1f9ab, 0x1f9ac, 0x1f9ad, 0x1f9cb, 0x1f9cc])

function tooNewEmoji(cp) {
  if (cp >= 0x1fa70 && cp <= 0x1faff) return !EMOJI_12_IN_EXTENDED_A.some(([a, b]) => cp >= a && cp <= b)
  return NEW_EMOJI_ELSEWHERE.has(cp)
}

function emojiProblems(lines) {
  const problems = []
  lines.forEach((line, row) => {
    for (const ch of line) {
      const cp = ch.codePointAt(0)
      if (tooNewEmoji(cp)) problems.push({ line: row + 1, ch, cp })
    }
  })
  return problems
}

function listLuau(target, out) {
  const stat = fs.statSync(target)
  if (stat.isDirectory()) {
    for (const name of fs.readdirSync(target).sort()) {
      if (name === 'node_modules' || name.startsWith('.')) continue
      listLuau(path.join(target, name), out)
    }
  } else if (/\.luau?$/.test(target)) {
    out.push(target)
  }
  return out
}

function syntaxProblems(root) {
  const problems = []
  const walk = (node) => {
    if (node.type === 'ERROR' || node.isMissing) {
      problems.push(node)
      return
    }
    for (let i = 0; i < node.childCount; i++) walk(node.child(i))
  }
  if (root.hasError) walk(root)
  return problems
}

async function main() {
  const targets = process.argv.slice(2)
  if (targets.length === 0) targets.push(path.join(__dirname, '..', '..', 'src'))
  let Parser
  try {
    Parser = require('web-tree-sitter')
  } catch (e) {
    console.error('Missing dependencies. Run: cd tools/luau-check && npm install --ignore-scripts')
    process.exitCode = 2
    return
  }
  const wtsDir = path.dirname(require.resolve('web-tree-sitter'))
  await Parser.init({ locateFile: (name) => path.join(wtsDir, name) })
  const wasm = path.join(path.dirname(require.resolve('tree-sitter-luau/package.json')), 'tree-sitter-luau.wasm')
  const Luau = await Parser.Language.load(wasm)
  const parser = new Parser()
  parser.setLanguage(Luau)

  const files = []
  for (const t of targets) listLuau(t, files)
  let bad = 0
  for (const file of files) {
    const src = fs.readFileSync(file, 'utf8')
    const tree = parser.parse(src)
    const lines = src.split('\n')
    const syntax = syntaxProblems(tree.rootNode)
    const globals = syntax.length ? [] : check(tree.rootNode)
    const emoji = emojiProblems(lines)
    if (syntax.length || globals.length || emoji.length) {
      bad++
      console.log(`✗ ${path.relative(process.cwd(), file)}`)
      for (const p of syntax.slice(0, 8)) {
        const r = p.startPosition.row
        console.log(`   line ${r + 1}: syntax ${p.isMissing ? 'error: missing ' + p.type : 'error'}  | ${(lines[r] || '').trim().slice(0, 100)}`)
      }
      for (const i of globals) console.log(`   line ${i.line}: ${i.kind} '${i.name}'`)
      for (const e of emoji) {
        const hex = e.cp.toString(16).toUpperCase()
        console.log(`   line ${e.line}: emoji ${e.ch} (U+${hex}) is newer than Emoji 12.0, so Roblox draws nothing`)
      }
    }
  }
  console.log(bad ? `${bad} of ${files.length} files have problems` : `All ${files.length} Luau files parse, no undefined globals or too-new emoji`)
  process.exitCode = bad ? 1 : 0
}

function fieldOf(node) {
  // field name of `node` in its parent, or null
  const parent = node.parent
  if (!parent) return null
  for (let i = 0; i < parent.childCount; i++) {
    if (parent.child(i).id === node.id) return parent.fieldNameForChild(i)
  }
  return null
}

function check(root) {
  const issues = []
  const scopes = [new Set()]
  const declare = (name) => scopes[scopes.length - 1].add(name)
  const visible = (name) => scopes.some((s) => s.has(name)) || KNOWN.has(name)
  const ref = (idNode, kind) => {
    const name = idNode.text
    if (name === 'self' || name === '_') return
    if (!visible(name)) issues.push({ line: idNode.startPosition.row + 1, name, kind })
  }
  const push = () => scopes.push(new Set())
  const pop = () => scopes.pop()

  // Expression walker: reports identifier reads in expression positions.
  function expr(node) {
    if (!node) return
    switch (node.type) {
      case 'identifier':
        ref(node, 'read of undefined')
        return
      case 'dot_index_expression':
        expr(node.childForFieldName('table'))
        return
      case 'method_index_expression':
        expr(node.childForFieldName('table'))
        return
      case 'cast_expression':
        expr(node.namedChild(0))
        return
      case 'function_definition':
        func(node, false, null)
        return
      case 'field': {
        const v = node.childForFieldName('value')
        const n = node.childForFieldName('name')
        if (v) expr(v)
        // [expr] = value form: name is an expression in brackets
        if (n && node.text.trim().startsWith('[')) expr(n)
        if (!v && !n) for (let i = 0; i < node.namedChildCount; i++) expr(node.namedChild(i))
        return
      }
      default:
        if (/type|^string_content$|^number$|^nil$|^true$|^false$|^comment$/.test(node.type)) return
        for (let i = 0; i < node.namedChildCount; i++) {
          const c = node.namedChild(i)
          if (/type/.test(c.type)) continue
          expr(c)
        }
    }
  }

  function func(node, isMethod, localName) {
    push()
    if (localName) declare(localName)
    if (isMethod) declare('self')
    const params = node.childForFieldName('parameters')
    if (params) {
      for (let i = 0; i < params.namedChildCount; i++) {
        const p = params.namedChild(i)
        const id = p.type === 'identifier' ? p : p.namedChild(0)
        if (id && id.type === 'identifier') declare(id.text)
      }
    }
    const body = node.childForFieldName('body')
    if (body) block(body, false)
    pop()
  }

  function assignTargets(list, isLocal) {
    const names = []
    for (let i = 0; i < list.namedChildCount; i++) {
      const c = list.namedChild(i)
      const f = list.fieldNameForChild(indexOfChild(list, c))
      if (f !== 'name') continue
      if (isLocal) {
        if (c.type === 'identifier') names.push(c.text)
      } else if (c.type === 'identifier') {
        if (!visible(c.text)) issues.push({ line: c.startPosition.row + 1, name: c.text, kind: 'assignment to undeclared global' })
      } else {
        expr(c) // a.b = ..., a[b] = ...
      }
    }
    return names
  }

  function indexOfChild(parent, child) {
    for (let i = 0; i < parent.childCount; i++) if (parent.child(i).id === child.id) return i
    return -1
  }

  function statement(node) {
    switch (node.type) {
      case 'variable_declaration': {
        // local a, b = x, y   |   local a
        const assign = node.namedChildren.find((c) => c.type === 'assignment_statement')
        if (assign) {
          const list = assign.namedChildren.find((c) => c.type === 'variable_list')
          const values = assign.namedChildren.find((c) => c.type === 'expression_list')
          if (values) expr(values)
          const names = list ? assignTargets(list, true) : []
          names.forEach(declare)
        } else {
          const list = node.namedChildren.find((c) => c.type === 'variable_list')
          if (list) assignTargets(list, true).forEach(declare)
          else for (const c of node.namedChildren) if (c.type === 'identifier') declare(c.text)
        }
        return
      }
      case 'assignment_statement': {
        const list = node.namedChildren.find((c) => c.type === 'variable_list')
        const values = node.namedChildren.find((c) => c.type === 'expression_list')
        if (values) expr(values)
        if (list) assignTargets(list, false)
        return
      }
      case 'update_statement': {
        const list = node.namedChildren.find((c) => c.type === 'variable_list')
        const values = node.namedChildren.find((c) => c.type === 'expression_list')
        if (values) expr(values)
        if (list) for (const c of list.namedChildren) expr(c)
        return
      }
      case 'function_declaration': {
        const name = node.childForFieldName('name')
        const isLocal = fieldOf(node) === 'local_declaration' || node.text.trim().startsWith('local')
        if (isLocal && name && name.type === 'identifier') {
          declare(name.text)
          func(node, false, name.text)
          return
        }
        let isMethod = false
        if (name) {
          if (name.type === 'identifier') {
            if (!visible(name.text)) issues.push({ line: name.startPosition.row + 1, name: name.text, kind: 'global function' })
          } else {
            if (name.type === 'method_index_expression') isMethod = true
            expr(name)
          }
        }
        func(node, isMethod, null)
        return
      }
      case 'for_statement': {
        const clause = node.childForFieldName('clause')
        push()
        if (clause) {
          if (clause.type === 'for_generic_clause') {
            const values = clause.namedChildren.find((c) => c.type === 'expression_list')
            if (values) expr(values)
            const list = clause.namedChildren.find((c) => c.type === 'variable_list')
            if (list) for (const c of list.namedChildren) if (c.type === 'identifier') declare(c.text)
          } else {
            for (const f of ['start', 'end', 'step']) expr(clause.childForFieldName(f))
            const n = clause.childForFieldName('name')
            if (n) declare(n.text)
          }
        }
        const body = node.childForFieldName('body')
        if (body) block(body, false)
        pop()
        return
      }
      case 'type_definition':
      case 'comment':
      case 'break_statement':
      case 'continue_statement':
      case 'goto_statement':
      case 'label_statement':
        return
      default: {
        // if/while/repeat/do/return/function_call/...: expressions + nested blocks
        for (let i = 0; i < node.namedChildCount; i++) {
          const c = node.namedChild(i)
          if (c.type === 'block') block(c, true)
          else if (/_statement$|_clause$/.test(c.type) && c.type !== 'return_statement') statement(c)
          else expr(c)
        }
      }
    }
  }

  function block(node, ownScope) {
    if (ownScope) push()
    for (let i = 0; i < node.namedChildCount; i++) statement(node.namedChild(i))
    if (ownScope) pop()
  }

  block(root, false)
  return issues
}

main().catch((e) => { console.error(e); process.exitCode = 2 })
