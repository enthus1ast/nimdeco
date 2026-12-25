#!/usr/bin/env python3
"""Generate gui/decomock_opcodes.nim from pydeco's opcodes.py registry."""
import ast, sys, textwrap

src = open(sys.argv[1]).read()
tree = ast.parse(src)

READ = {}   # name -> dict(code, category, description, result_keys, writable, confirmed_set)
WRITE = {}  # name -> dict(opcode, confirmed, doc, params)
PUSH = {}

def lit(node):
    # the WRITE params schemas mix real literals with type names (bool, str,
    # dict, int, [dict], [str], ...); map those to placeholder values
    if isinstance(node, ast.Name):
        return {'bool': True, 'str': '', 'dict': {}, 'int': 0}[node.id]
    if isinstance(node, ast.List):
        return [lit(e) for e in node.elts]
    if isinstance(node, ast.Dict):
        return {lit(k): lit(v) for k, v in zip(node.keys, node.values)}
    return ast.literal_eval(node)

for node in tree.body:
    if isinstance(node, ast.AnnAssign) and getattr(node.target, 'id', '') in ('READ', 'WRITE', 'PUSH'):
        target = node.target.id
        d = node.value
        if not isinstance(d, ast.Dict):
            continue
        for k, v in zip(d.keys, d.values):
            name = k.value
            if target == 'READ':
                # Op(code, category, description, result_keys, writable, confirmed_set)
                assert isinstance(v, ast.Call) and v.func.id == 'Op', ast.dump(v)
                args = [lit(a) for a in v.args]
                kw = {kwd.arg: lit(kwd.value) for kwd in v.keywords}
                code = args[0]; category = args[1]; description = args[2]
                result_keys = args[3] if len(args) > 3 else kw.get('result_keys', [])
                writable = args[4] if len(args) > 4 else kw.get('writable', False)
                confirmed = args[5] if len(args) > 5 else kw.get('confirmed_set', False)
                READ[name] = dict(code=code, category=category, description=description,
                                  result_keys=result_keys, writable=writable, confirmed_set=confirmed)
            elif target == 'WRITE':
                w = lit(v)
                WRITE[name] = w
            elif target == 'PUSH':
                assert isinstance(v, ast.Call)
                args = [lit(a) for a in v.args]
                PUSH[name] = dict(code=args[0], category=args[1], description=args[2],
                                  result_keys=args[3] if len(args) > 3 else [])

def nim_str(s):
    return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'

def example_json(params, indent=0):
    """Build an example JSON value from a pydeco params schema."""
    pad = '  ' * indent
    if isinstance(params, dict):
        if not params:
            return '{}'
        parts = []
        for k, v in params.items():
            parts.append(f'{pad}  "{k}": {example_json(v, indent + 1)}')
        return '{\n' + ',\n'.join(parts) + f'\n{pad}}}'
    if isinstance(params, bool):
        return 'true' if params else 'false'
    if isinstance(params, str):
        return '""'
    if isinstance(params, int):
        return '0'
    if isinstance(params, list):
        if not params:
            return '[]'
        inner = example_json(params[0], indent + 1)
        return '[\n' + '  ' * (indent + 1) + inner + f'\n{pad}]'
    return 'null'

out = []
out.append('## decomock_opcodes: the Deco business-v2 opcode registry, generated from')
out.append('## pydeco/src/pydeco/opcodes.py (v0.2.0). DO NOT EDIT BY HAND — regenerate with')
out.append('## tools/gen_opcodes.py. This mirrors what nimdeco/opcodes.nim will export.')
out.append('')
out.append('import std/tables')
out.append('')
out.append('type')
out.append('  Op* = object')
out.append('    code*: int          ## the business-v2 opcode')
out.append('    category*: string   ## system, network, wifi, devices, clients, dhcp, ...')
out.append('    description*: string')
out.append('    resultKeys*: seq[string]  ## known result keys of the response')
out.append('    writable*: bool     ## a SET/ADD/... exists for this domain')
out.append('    confirmedSet*: bool ## a write was observed in a capture')
out.append('')
out.append('  WriteOp* = object')
out.append('    code*: int')
out.append('    doc*: string')
out.append('    confirmed*: bool    ## observed in a capture; inferred ones need extra guard')
out.append('    paramsDoc*: string  ## example JSON params (from the schema)')
out.append('')

# READ table
out.append('let READ* = toTable({')
for name, op in READ.items():
    out.append(f'  "{name}": Op(code: 0x{op["code"]:04X}, category: "{op["category"]}",')
    out.append(f'    description: "{op["description"]}",')
    out.append(f'    resultKeys: @[{", ".join(nim_str(k) for k in op["result_keys"])}],')
    out.append(f'    writable: {str(op["writable"]).lower()}, confirmedSet: {str(op["confirmed_set"]).lower()}),')
out.append('})')
out.append('')

# WRITE table
out.append('let WRITE* = toTable({')
for name, w in WRITE.items():
    out.append(f'  "{name}": WriteOp(code: 0x{w["opcode"]:04X}, confirmed: {str(w["confirmed"]).lower()},')
    doc = w['doc'].replace('\\', '\\\\').replace('"', '\\"').replace('\n', ' ')
    out.append(f'    doc: "{doc}",')
    ex = example_json(w.get('params', {}))
    # store as a single-line-ish string with real newlines escaped
    ex_escaped = ex.replace('\n', '\\n').replace('"', '\\"')
    out.append(f'    paramsDoc: "{ex_escaped}"),')
out.append('})')
out.append('')

# PUSH table
out.append('let PUSH* = toTable({')
for name, op in PUSH.items():
    out.append(f'  "{name}": Op(code: 0x{op["code"]:04X}, category: "{op["category"]}",')
    out.append(f'    description: "{op["description"]}",')
    out.append(f'    resultKeys: @[{", ".join(nim_str(k) for k in op["result_keys"])}]),')
out.append('})')
out.append('')

# categories in a stable order
cats = []
for op in READ.values():
    if op['category'] not in cats:
        cats.append(op['category'])
out.append('const CATEGORIES* = [' + ', '.join(f'"{c}"' for c in cats) + ']')
out.append('')
out.append('proc readByName*(name: string): Op =')
out.append('  if name in READ: READ[name] else: Op()')
out.append('')
out.append('proc writeByName*(name: string): WriteOp =')
out.append('  if name in WRITE: WRITE[name] else: WriteOp()')
out.append('')
out.append('proc nameByCode*(code: int): string =')
out.append('  for name, op in READ:')
out.append('    if op.code == code: return name')
out.append('  for name, op in WRITE:')
out.append('    if op.code == code: return name')
out.append('  for name, op in PUSH:')
out.append('    if op.code == code: return name')
out.append('  result = ""')
out.append('')

sys.stdout.write('\n'.join(out))
print(f"# READ: {len(READ)}  WRITE: {len(WRITE)}  PUSH: {len(PUSH)}  categories: {cats}", file=sys.stderr)