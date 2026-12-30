#!/usr/bin/env bash
set -euo pipefail

SCRIPT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="${1:-${TARGET_DIR:-.}}"
if [[ "$TARGET" = /* ]]; then
  ROOT="$TARGET"
else
  ROOT="$SCRIPT_ROOT/$TARGET"
fi
mkdir -p "$ROOT"
ROOT="$(cd "$ROOT" && pwd)"
cd "$ROOT"

# Never wipe the target directory. Preserve .git, existing engines, workflows,
# user files, and all unrelated project content; only write generated paths.
mkdir -p src/luraph_deob tests .github/workflows

cat > src/luraph_deob/__init__.py <<'PYEOF'
from .core import deobfuscate, deobfuscate_file
__all__ = ["deobfuscate", "deobfuscate_file"]
PYEOF

cat > src/luraph_deob/ast_nodes.py <<'PYEOF'
from dataclasses import dataclass, field
from typing import Any, List, Optional

class Node: pass

@dataclass
class Block(Node):
    body: List[Any] = field(default_factory=list)
@dataclass
class LocalAssign(Node):
    names: List[str] = field(default_factory=list)
    values: List[Any] = field(default_factory=list)
@dataclass
class Assign(Node):
    targets: List[Any] = field(default_factory=list)
    values: List[Any] = field(default_factory=list)
@dataclass
class CallStat(Node):
    call: Any = None
@dataclass
class If(Node):
    cond: Any = None
    then_body: Optional[Any] = None
    else_body: Optional[Any] = None
@dataclass
class While(Node):
    cond: Any = None
    body: Any = None
@dataclass
class Repeat(Node):
    body: Any = None
    cond: Any = None
@dataclass
class NumericFor(Node):
    var: str = ""
    start: Any = None
    stop: Any = None
    step: Any = None
    body: Any = None
@dataclass
class GenericFor(Node):
    vars: List[str] = field(default_factory=list)
    exprs: List[Any] = field(default_factory=list)
    body: Any = None
@dataclass
class FunctionDef(Node):
    name: Any = None
    params: List[str] = field(default_factory=list)
    body: Any = None
@dataclass
class Return(Node):
    values: List[Any] = field(default_factory=list)
@dataclass
class Break(Node): pass
@dataclass
class Do(Node):
    body: Any = None
@dataclass
class Label(Node):
    name: str = ""
@dataclass
class Goto(Node):
    name: str = ""
@dataclass
class Nil(Node): pass
@dataclass
class Bool(Node):
    value: bool = False
@dataclass
class Number(Node):
    value: Any = 0
@dataclass
class Str(Node):
    value: str = ""
@dataclass
class Vararg(Node): pass
@dataclass
class Name(Node):
    id: str = ""
@dataclass
class Index(Node):
    obj: Any = None
    key: Any = None
@dataclass
class Call(Node):
    func: Any = None
    args: List[Any] = field(default_factory=list)
    method: Optional[str] = None
@dataclass
class BinOp(Node):
    op: str = ""
    left: Any = None
    right: Any = None
@dataclass
class UnOp(Node):
    op: str = ""
    operand: Any = None
@dataclass
class Paren(Node):
    expr: Any = None
@dataclass
class Table(Node):
    fields: List[Any] = field(default_factory=list)
@dataclass
class FunctionExpr(Node):
    params: List[str] = field(default_factory=list)
    body: Any = None
PYEOF

cat > src/luraph_deob/lexer.py <<'PYEOF'
import re

KEYWORDS = {
    'and','break','do','else','elseif','end','false','for','function',
    'goto','if','in','local','nil','not','or','repeat','return','then',
    'true','until','while'
}
class LexError(Exception): pass
class Token:
    __slots__ = ('kind', 'value', 'line')
    def __init__(self, kind, value, line):
        self.kind, self.value, self.line = kind, value, line
    def __repr__(self):
        return f"Token({self.kind!r}, {self.value!r}, line={self.line})"

TWO_OP = {'==','~=','<=','>=','//','<<','>>','..','::'}
ONE_OP = set('+-*/%^#&~|<>=(){}[];:.,')

def tokenize(src):
    toks, i, n, line = [], 0, len(src), 1
    while i < n:
        c = src[i]
        if c in ' \t\r':
            i += 1; continue
        if c == '\n':
            line += 1; i += 1; continue
        if src.startswith('--', i):
            j = i + 2
            if j < n and src[j] == '[':
                m = re.match(r'\[(=*)\[', src[j:])
                if m:
                    close = ']' + m.group(1) + ']'
                    end = src.find(close, j + len(m.group(0)))
                    end = n if end == -1 else end + len(close)
                    line += src.count('\n', i, end); i = end; continue
            end = src.find('\n', i)
            i = n if end == -1 else end; continue
        if c == '[':
            m = re.match(r'\[(=*)\[', src[i:])
            if m:
                close = ']' + m.group(1) + ']'
                start = i + len(m.group(0))
                end = src.find(close, start)
                if end == -1: raise LexError('unterminated long string')
                body = src[start:end]
                if body.startswith('\n'): body = body[1:]
                toks.append(Token('string', body, line))
                line += src.count('\n', i, end)
                i = end + len(close); continue
        if c in "\"'":
            j, buf = i + 1, []
            esc = {'n':'\n','t':'\t','r':'\r','\\':'\\','"':'"',"'" :"'",'0':'\0'}
            while j < n and src[j] != c:
                if src[j] == '\\' and j + 1 < n:
                    buf.append(esc.get(src[j+1], src[j+1])); j += 2
                else:
                    if src[j] == '\n': line += 1
                    buf.append(src[j]); j += 1
            if j >= n: raise LexError('unterminated string')
            toks.append(Token('string', ''.join(buf), line)); i = j + 1; continue
        if c.isdigit() or (c == '.' and i + 1 < n and src[i+1].isdigit()):
            m = re.match(r'0[xX][0-9A-Fa-f]+|0[bB][01]+|\d+\.?\d*(?:[eE][+-]?\d+)?|\.\d+(?:[eE][+-]?\d+)?', src[i:])
            s = m.group(0); toks.append(Token('number', s, line)); i += len(s); continue
        if c.isalpha() or c == '_':
            m = re.match(r'[A-Za-z_][A-Za-z0-9_]*', src[i:])
            s = m.group(0); toks.append(Token('kw' if s in KEYWORDS else 'name', s, line))
            i += len(s); continue
        if src[i:i+3] == '...':
            toks.append(Token('op', '...', line)); i += 3; continue
        if src[i:i+2] in TWO_OP:
            toks.append(Token('op', src[i:i+2], line)); i += 2; continue
        if c in ONE_OP:
            toks.append(Token('op', c, line)); i += 1; continue
        raise LexError(f"unexpected character {c!r} at line {line}")
    toks.append(Token('eof', '', line))
    return toks
PYEOF

cat > src/luraph_deob/parser.py <<'PYEOF'
from .lexer import tokenize
from . import ast_nodes as A

class ParseError(Exception): pass
PREC = {
    'or': (1,2), 'and': (2,3),
    '<': (3,4), '>': (3,4), '<=': (3,4), '>=': (3,4), '~=': (3,4), '==': (3,4),
    '|': (4,5), '~': (5,6), '&': (6,7), '<<': (7,8), '>>': (7,8),
    '..': (8,8), '+': (9,10), '-': (9,10),
    '*': (10,11), '/': (10,11), '//': (10,11), '%': (10,11), '^': (12,12)
}
def _num(s):
    if s.startswith(('0x','0X')): return int(s,16)
    if s.startswith(('0b','0B')): return int(s,2)
    if any(x in s for x in '.eE'): return float(s)
    return int(s)

class Parser:
    def __init__(self, tokens): self.toks, self.i = tokens, 0
    def cur(self): return self.toks[self.i]
    def peek(self,k=0): return self.toks[min(self.i+k,len(self.toks)-1)]
    def advance(self): t=self.cur(); self.i+=1; return t
    def at(self,kind,value=None):
        t=self.cur(); return t.kind==kind and (value is None or t.value==value)
    def accept(self,kind,value=None):
        return self.advance() if self.at(kind,value) else None
    def expect(self,kind,value=None):
        if not self.at(kind,value): raise ParseError(f"expected {kind}:{value} got {self.cur()}")
        return self.advance()
    def expect_name(self): return self.expect('name').value
    def parse_chunk(self): return self.parse_block(set())
    def parse_block(self,stops):
        body=[]
        while not self.at('eof') and not (self.cur().kind in ('kw','op') and self.cur().value in stops):
            if self.accept('op',';'): continue
            st=self.parse_statement()
            if st is not None: body.append(st)
            if isinstance(st,A.Return): break
        return A.Block(body)
    def parse_statement(self):
        t=self.cur()
        if t.kind=='kw':
            if t.value=='local': return self.parse_local()
            if t.value=='function': return self.parse_function_def()
            if t.value=='if': return self.parse_if()
            if t.value=='while': return self.parse_while()
            if t.value=='repeat': return self.parse_repeat()
            if t.value=='for': return self.parse_for()
            if t.value=='do':
                self.advance(); b=self.parse_block({'end'}); self.expect('kw','end'); return A.Do(b)
            if t.value=='return': return self.parse_return()
            if t.value=='break': self.advance(); return A.Break()
            if t.value=='goto': self.advance(); return A.Goto(self.expect_name())
        if t.kind=='op' and t.value=='::':
            self.advance(); name=self.expect_name(); self.expect('op','::'); return A.Label(name)
        return self.parse_expr_statement()
    def parse_local(self):
        self.expect('kw','local')
        if self.accept('kw','function'):
            name=self.expect_name(); p,b=self.parse_funcbody()
            return A.LocalAssign([name],[A.FunctionExpr(p,b)])
        names=[self.expect_name()]
        while self.accept('op',','): names.append(self.expect_name())
        vals=self.parse_exprlist() if self.accept('op','=') else []
        return A.LocalAssign(names,vals)
    def parse_function_def(self):
        self.expect('kw','function'); name=self.parse_funcname(); p,b=self.parse_funcbody()
        return A.FunctionDef(name,p,b)
    def parse_funcname(self):
        node=A.Name(self.expect_name())
        while self.accept('op','.'): node=A.Index(node,A.Str(self.expect_name()))
        if self.accept('op',':'): node=A.Index(node,A.Str(self.expect_name()))
        return node
    def parse_funcbody(self):
        self.expect('op','('); params=[]
        if not self.at('op',')'):
            if self.accept('op','...'): params.append('...')
            else:
                params.append(self.expect_name())
                while self.accept('op',','):
                    if self.accept('op','...'): params.append('...'); break
                    params.append(self.expect_name())
        self.expect('op',')'); body=self.parse_block({'end'}); self.expect('kw','end')
        return params,body
    def parse_if(self):
        self.expect('kw','if'); cond=self.parse_expr(); self.expect('kw','then')
        node=A.If(cond,self.parse_block({'elseif','else','end'}),None); cur=node
        while self.accept('kw','elseif'):
            c=self.parse_expr(); self.expect('kw','then')
            nxt=A.If(c,self.parse_block({'elseif','else','end'}),None)
            cur.else_body=A.Block([nxt]); cur=nxt
        if self.accept('kw','else'): cur.else_body=self.parse_block({'end'})
        self.expect('kw','end'); return node
    def parse_while(self):
        self.expect('kw','while'); c=self.parse_expr(); self.expect('kw','do')
        b=self.parse_block({'end'}); self.expect('kw','end'); return A.While(c,b)
    def parse_repeat(self):
        self.expect('kw','repeat'); b=self.parse_block({'until'}); self.expect('kw','until')
        return A.Repeat(b,self.parse_expr())
    def parse_for(self):
        self.expect('kw','for'); name=self.expect_name()
        if self.accept('op','='):
            start=self.parse_expr(); self.expect('op',','); stop=self.parse_expr()
            step=self.parse_expr() if self.accept('op',',') else None
            self.expect('kw','do'); b=self.parse_block({'end'}); self.expect('kw','end')
            return A.NumericFor(name,start,stop,step,b)
        names=[name]
        while self.accept('op',','): names.append(self.expect_name())
        self.expect('kw','in'); exprs=self.parse_exprlist(); self.expect('kw','do')
        b=self.parse_block({'end'}); self.expect('kw','end'); return A.GenericFor(names,exprs,b)
    def parse_return(self):
        self.expect('kw','return'); vals=[]
        if not (self.cur().kind=='eof' or self.cur().value in ('end','until','else','elseif',';')):
            vals=self.parse_exprlist()
        self.accept('op',';'); return A.Return(vals)
    def parse_expr_statement(self):
        first=self.parse_suffixed()
        if self.at('op','=') or self.at('op',','):
            targets=[first]
            while self.accept('op',','): targets.append(self.parse_suffixed())
            self.expect('op','='); return A.Assign(targets,self.parse_exprlist())
        if not isinstance(first,A.Call): raise ParseError("statement must be assignment or function call")
        return A.CallStat(first)
    def parse_exprlist(self):
        out=[self.parse_expr()]
        while self.accept('op',','): out.append(self.parse_expr())
        return out
    def parse_expr(self,min_bp=0):
        t=self.cur()
        if (t.kind=='op' and t.value in ('-','#','~')) or (t.kind=='kw' and t.value=='not'):
            op=self.advance().value; left=A.UnOp(op,self.parse_expr(11))
        else: left=self.parse_suffixed()
        while True:
            t=self.cur(); op=t.value if t.kind in ('op','kw') and t.value in PREC else None
            if op is None: break
            lbp,rbp=PREC[op]
            if lbp<min_bp: break
            self.advance(); left=A.BinOp(op,left,self.parse_expr(rbp))
        return left
    def parse_suffixed(self):
        node=self.parse_primary()
        while True:
            if self.accept('op','.'): node=A.Index(node,A.Str(self.expect_name()))
            elif self.accept('op','['):
                key=self.parse_expr(); self.expect('op',']'); node=A.Index(node,key)
            elif self.accept('op',':'):
                method=self.expect_name(); node=A.Call(node,self.parse_args(),method)
            elif self.at('op','(') or self.at('op','{') or self.at('string'):
                node=A.Call(node,self.parse_args())
            else: break
        return node
    def parse_primary(self):
        t=self.cur()
        if t.kind=='number': self.advance(); return A.Number(_num(t.value))
        if t.kind=='string': self.advance(); return A.Str(t.value)
        if t.kind=='name': self.advance(); return A.Name(t.value)
        if t.kind=='kw':
            if t.value=='nil': self.advance(); return A.Nil()
            if t.value=='true': self.advance(); return A.Bool(True)
            if t.value=='false': self.advance(); return A.Bool(False)
            if t.value=='function':
                self.advance(); p,b=self.parse_funcbody(); return A.FunctionExpr(p,b)
        if t.kind=='op' and t.value=='...': self.advance(); return A.Vararg()
        if self.accept('op','('):
            e=self.parse_expr(); self.expect('op',')'); return A.Paren(e)
        if self.at('op','{'): return self.parse_table()
        raise ParseError(f"unexpected token {t}")
    def parse_args(self):
        if self.accept('op','('):
            args=[] if self.at('op',')') else self.parse_exprlist()
            self.expect('op',')'); return args
        if self.at('op','{'): return [self.parse_table()]
        if self.at('string'): return [A.Str(self.advance().value)]
        raise ParseError("expected call arguments")
    def parse_table(self):
        self.expect('op','{'); fields=[]
        while not self.at('op','}'):
            if self.accept('op','['):
                k=self.parse_expr(); self.expect('op',']'); self.expect('op','=')
                fields.append(('kv',k,self.parse_expr()))
            elif self.at('name') and self.peek(1).value=='=':
                k=A.Str(self.advance().value); self.advance(); fields.append(('kv',k,self.parse_expr()))
            else: fields.append(('item',self.parse_expr()))
            if not (self.accept('op',',') or self.accept('op',';')): break
        self.expect('op','}'); return A.Table(fields)

def parse(src): return Parser(tokenize(src)).parse_chunk()
PYEOF

cat > src/luraph_deob/lua_eval.py <<'PYEOF'
import math
from . import ast_nodes as A
class EvalError(Exception): pass
M32=0xFFFFFFFF
def _to_i(x): return int(x)&M32
def _band(*a):
    r=_to_i(a[0])
    for v in a[1:]: r &= _to_i(v)
    return r
def _bor(*a):
    r=0
    for v in a: r |= _to_i(v)
    return _to_i(r)
def _bxor(*a):
    r=0
    for v in a: r ^= _to_i(v)
    return _to_i(r)
def _bnot(a): return _to_i(~int(a))
def _shl(a,b): return _to_i(int(a) << (int(b)&31))
def _shr(a,b): return _to_i(int(a) >> (int(b)&31))
def _floor(x): return int(math.floor(x))
def _ceil(x): return int(math.ceil(x))
BUILTINS={
 'math':{'floor':_floor,'ceil':_ceil,'abs':abs,'max':max,'min':min,'sqrt':math.sqrt,'fmod':math.fmod,'pow':pow},
 'bit':{'band':_band,'bor':_bor,'bxor':_bxor,'bnot':_bnot,'lshift':_shl,'rshift':_shr,'tobit':_to_i},
 'bit32':{'band':_band,'bor':_bor,'bxor':_bxor,'bnot':_bnot,'lshift':_shl,'rshift':_shr,'extract':lambda n,f,w=1:_to_i((int(n)>>int(f))&((1<<int(w))-1))},
 'tostring':str,'tonumber':lambda x,b=None:x,'string':{'len':len,'byte':lambda s:ord(s[0]) if s else None}
}
def apply_op(op,a,b):
    ops={'+':lambda:a+b,'-':lambda:a-b,'*':lambda:a*b,'/':lambda:a/b,'//':lambda:a//b,'%':lambda:a%b,'^':lambda:a**b,'..':lambda:str(a)+str(b),'==':lambda:a==b,'~=':lambda:a!=b,'<':lambda:a<b,'>':lambda:a>b,'<=':lambda:a<=b,'>=':lambda:a>=b,'&':lambda:_band(a,b),'|':lambda:_bor(a,b),'~':lambda:_bxor(a,b),'<<':lambda:_shl(a,b),'>>':lambda:_shr(a,b)}
    if op not in ops: raise EvalError(f"unsupported operator {op!r}")
    return ops[op]()
class Evaluator:
    def __init__(self,env=None):
        self.env={k:(dict(v) if isinstance(v,dict) else v) for k,v in BUILTINS.items()}
        if env:
            for k,v in env.items():
                if isinstance(v,dict) and isinstance(self.env.get(k),dict): self.env[k].update(v)
                else: self.env[k]=v
    def eval(self,node,scope=None):
        scope={} if scope is None else scope
        if isinstance(node,A.Number): return node.value
        if isinstance(node,A.Str): return node.value
        if isinstance(node,A.Bool): return node.value
        if isinstance(node,A.Nil): return None
        if isinstance(node,A.Paren): return self.eval(node.expr,scope)
        if isinstance(node,A.Name):
            if node.id in scope: return scope[node.id]
            if node.id in self.env: return self.env[node.id]
            raise EvalError(f"unknown name {node.id!r}")
        if isinstance(node,A.Index):
            obj=self.eval(node.obj,scope); key=self.eval(node.key,scope)
            try: return obj.get(key) if isinstance(obj,dict) else obj[int(key)] if isinstance(obj,(list,tuple)) else obj[key]
            except (KeyError,IndexError,TypeError): return None
        if isinstance(node,A.BinOp):
            a=self.eval(node.left,scope)
            if node.op=='and': return a and self.eval(node.right,scope)
            if node.op=='or': return a or self.eval(node.right,scope)
            return apply_op(node.op,a,self.eval(node.right,scope))
        if isinstance(node,A.UnOp):
            v=self.eval(node.operand,scope)
            if node.op=='-': return -v
            if node.op=='not': return not v
            if node.op=='~': return _bnot(v)
            if node.op=='#': return len(v)
        if isinstance(node,A.Call):
            f=self.eval(node.func,scope)
            if node.method: f=self.eval(A.Index(node.func,A.Str(node.method)),scope)
            if not callable(f): raise EvalError(f"not callable: {f!r}")
            return f(*[self.eval(a,scope) for a in node.args])
        raise EvalError(f"cannot evaluate {type(node).__name__}")
def eval_table(node,ev):
    if not isinstance(node,A.Table): raise EvalError("expected table constructor")
    out={}; idx=1
    for f in node.fields:
        if f[0]=='item': out[idx]=ev.eval(f[1]); idx+=1
        else: out[ev.eval(f[1])]=ev.eval(f[2])
    return out
PYEOF

cat > src/luraph_deob/ir.py <<'PYEOF'
from dataclasses import dataclass
from typing import Any, List
@dataclass
class IRLoadK: dst: Any; kidx: int
@dataclass
class IRLoadI: dst: Any; value: Any
@dataclass
class IRMove: dst: Any; src: Any
@dataclass
class IRBin: op: str; dst: Any; a: Any; b: Any
@dataclass
class IRUn: op: str; dst: Any; a: Any
@dataclass
class IRRet: values: List[Any]
@dataclass
class IRJump: target: int
@dataclass
class IRJumpIf: cond: Any; target: int
@dataclass
class IRCall: dst: Any; func: Any; args: List[Any]
PYEOF

cat > src/luraph_deob/extract.py <<'PYEOF'
from . import ast_nodes as A
from .lua_eval import Evaluator,eval_table,EvalError
def walk(node):
    yield node
    if not isinstance(node,A.Node): return
    for f in node.__dataclass_fields__:
        v=getattr(node,f)
        if isinstance(v,list):
            for x in v:
                if isinstance(x,A.Node): yield from walk(x)
                elif isinstance(x,tuple):
                    for y in x:
                        if isinstance(y,A.Node): yield from walk(y)
        elif isinstance(v,A.Node): yield from walk(v)
def expr_has_name(node,name):
    return any(isinstance(n,A.Name) and n.id==name for n in walk(node))
def _cond_op_value(cond):
    if isinstance(cond,A.BinOp) and cond.op=='==':
        if isinstance(cond.left,A.Name) and isinstance(cond.right,A.Number): return cond.left.id,cond.right.value
        if isinstance(cond.right,A.Name) and isinstance(cond.left,A.Number): return cond.right.id,cond.left.value
    return None
def flatten_if(node):
    arms=[]; cur=node
    while isinstance(cur,A.If):
        cv=_cond_op_value(cur.cond)
        if cv is None: break
        arms.append((cv[0],cv[1],cur.then_body))
        nxt=cur.else_body.body[0] if cur.else_body and len(cur.else_body.body)==1 and isinstance(cur.else_body.body[0],A.If) else None
        cur=nxt
    return arms
def find_proto_identifiers(arms):
    lhs=set(); rhs=set()
    for _,_,block in arms:
        for st in block.body:
            if isinstance(st,A.Assign):
                for t,v in zip(st.targets,st.values):
                    if isinstance(t,A.Index) and isinstance(t.obj,A.Name): lhs.add(t.obj.id)
                    for n in walk(v):
                        if isinstance(n,A.Index) and isinstance(n.obj,A.Name): rhs.add(n.obj.id)
    reg=next(iter(lhs),None)
    const=next((x for x in rhs if x!=reg),None)
    return reg,const
def analyze_loop(loop):
    ev=Evaluator(); body=loop.body.body if isinstance(loop.body,A.Block) else []
    disp=next((s for s in body if isinstance(s,A.If)),None)
    if disp is None: return None
    arms=flatten_if(disp)
    if not arms or not all(a[0]==arms[0][0] for a in arms): return None
    instr_name=code_table=None
    for st in body:
        if isinstance(st,A.LocalAssign) and len(st.names)==1 and st.values and isinstance(st.values[0],A.Index) and isinstance(st.values[0].obj,A.Name):
            instr_name,code_table=st.names[0],st.values[0].obj.id; break
    if instr_name is None: return None
    fields={}
    for st in body:
        if isinstance(st,A.LocalAssign) and len(st.names)==len(st.values)==1 and st.names[0]!=instr_name and expr_has_name(st.values[0],instr_name):
            fields[st.names[0]]=st.values[0]
    if not fields: return None
    decoders={}
    for nm,expr in fields.items():
        def make(expr=expr,name=instr_name):
            def decode(instr):
                try: return int(ev.eval(expr,scope={name:instr}))
                except (EvalError,TypeError,ValueError,OverflowError): return 0
            return decode
        decoders[nm]=make()
    reg,const=find_proto_identifiers(arms)
    if not reg: return None
    return {'loop':loop,'arms':arms,'dispatch_var':arms[0][0],'instr_name':instr_name,'code_table':code_table,'const_table':const,'reg_table':reg,'decoders':decoders,'field_exprs':fields}
def find_local_table(ast,name,ev):
    if not name: return None
    for n in walk(ast):
        if isinstance(n,A.LocalAssign) and len(n.names)==1 and n.names[0]==name and n.values and isinstance(n.values[0],A.Table):
            try: return eval_table(n.values[0],ev)
            except EvalError: return None
    return None
PYEOF

cat > src/luraph_deob/handlers.py <<'PYEOF'
from . import ast_nodes as A
from .lua_eval import Evaluator,EvalError
from . import ir
def ev_field(expr,fv):
    try: return Evaluator().eval(expr,scope=dict(fv))
    except (EvalError,TypeError,ValueError): return None
def _is_index_of(node,table):
    return table is not None and isinstance(node,A.Index) and isinstance(node.obj,A.Name) and node.obj.id==table
def _operand(node,reg,const):
    if _is_index_of(node,reg): return ('R',('EXPR',node.key))
    if _is_index_of(node,const): return ('K',('EXPR',node.key))
    if isinstance(node,A.Number): return ('IMM',('EXPR',node))
    return None
def _resolve_operand(op,fv):
    kind,(tag,expr)=op
    return (kind,ev_field(expr,fv)) if tag=='EXPR' else op
def classify(block,reg,const):
    for st in block.body:
        if isinstance(st,A.Return) and st.values:
            v=st.values[0]
            if _is_index_of(v,reg):
                return lambda fv,expr=v.key: ir.IRRet([('R',ev_field(expr,fv))])
            if _is_index_of(v,const):
                return lambda fv,expr=v.key: ir.IRRet([('K',ev_field(expr,fv))])
            if isinstance(v,A.Number): return lambda fv,val=v.value: ir.IRRet([('IMM',val)])
        if isinstance(st,A.Assign) and st.targets and st.values:
            tgt,val=st.targets[0],st.values[0]
            if not _is_index_of(tgt,reg): continue
            if _is_index_of(val,const):
                return lambda fv,d=tgt.key,k=val.key: ir.IRLoadK(('R',ev_field(d,fv)),ev_field(k,fv))
            if _is_index_of(val,reg):
                return lambda fv,d=tgt.key,s=val.key: ir.IRMove(('R',ev_field(d,fv)),('R',ev_field(s,fv)))
            if isinstance(val,A.Number):
                return lambda fv,d=tgt.key,v=val.value: ir.IRLoadI(('R',ev_field(d,fv)),v)
            if isinstance(val,A.BinOp):
                lo,ro=_operand(val.left,reg,const),_operand(val.right,reg,const)
                if lo and ro:
                    return lambda fv,d=tgt.key,op=val.op,lo=lo,ro=ro: ir.IRBin(op,('R',ev_field(d,fv)),_resolve_operand(lo,fv),_resolve_operand(ro,fv))
            if isinstance(val,A.UnOp):
                o=_operand(val.operand,reg,const)
                if o: return lambda fv,d=tgt.key,op=val.op,o=o: ir.IRUn(op,('R',ev_field(d,fv)),_resolve_operand(o,fv))
    return None
def build_handlers(proto):
    out={}
    for _,opval,block in proto['arms']:
        fn=classify(block,proto['reg_table'],proto['const_table'])
        if fn: out[opval]=fn
    return out
PYEOF

cat > src/luraph_deob/lifter.py <<'PYEOF'
def lift(proto,code,consts,handlers):
    out=[]
    for instr in code:
        fields={}
        for name,fn in proto['decoders'].items():
            try: fields[name]=fn(instr)
            except Exception: fields[name]=0
        fn=handlers.get(fields.get(proto['dispatch_var']))
        if fn:
            node=fn(fields)
            if node is not None: out.append(node)
    return out
PYEOF

cat > src/luraph_deob/optimize.py <<'PYEOF'
from . import ir
def _apply(op,a,b):
    funcs={'+':lambda:a+b,'-':lambda:a-b,'*':lambda:a*b,'/':lambda:a/b,'//':lambda:a//b,'%':lambda:a%b,'^':lambda:a**b,'..':lambda:str(a)+str(b),'and':lambda:a and b,'or':lambda:a or b,'&':lambda:int(a)&int(b),'|':lambda:int(a)|int(b),'~':lambda:int(a)^int(b),'<<':lambda:int(a)<<int(b),'>>':lambda:int(a)>>int(b),'==':lambda:a==b,'~=':lambda:a!=b,'<':lambda:a<b,'>':lambda:a>b,'<=':lambda:a<=b,'>=':lambda:a>=b}
    if op not in funcs: raise ValueError(f"unsupported op {op!r}")
    return funcs[op]()
def optimize(program,consts):
    consts=consts or {}; cmap={}; out=[]
    def resolve(op):
        if op[0]=='R' and op in cmap: return ('IMM',cmap[op])
        if op[0]=='K': return ('IMM',consts.get(op[1]))
        return op
    for ins in program:
        if isinstance(ins,ir.IRLoadK): cmap[ins.dst]=consts.get(ins.kidx)
        elif isinstance(ins,ir.IRLoadI): cmap[ins.dst]=ins.value
        elif isinstance(ins,ir.IRMove):
            src=resolve(ins.src)
            if src[0]=='IMM': cmap[ins.dst]=src[1]
            else: out.append(ir.IRMove(ins.dst,src))
        elif isinstance(ins,ir.IRBin):
            a,b=resolve(ins.a),resolve(ins.b)
            if a[0]==b[0]=='IMM' and a[1] is not None and b[1] is not None:
                try: cmap[ins.dst]=_apply(ins.op,a[1],b[1])
                except Exception: out.append(ir.IRBin(ins.op,ins.dst,a,b))
            else: out.append(ir.IRBin(ins.op,ins.dst,a,b))
        elif isinstance(ins,ir.IRUn):
            a=resolve(ins.a)
            if a[0]=='IMM' and a[1] is not None:
                try:
                    v=a[1]
                    if ins.op=='-': cmap[ins.dst]=-v
                    elif ins.op=='not': cmap[ins.dst]=not v
                    elif ins.op=='~': cmap[ins.dst]=~int(v)
                    elif ins.op=='#': cmap[ins.dst]=len(v)
                    else: out.append(ir.IRUn(ins.op,ins.dst,a))
                except Exception: out.append(ir.IRUn(ins.op,ins.dst,a))
            else: out.append(ir.IRUn(ins.op,ins.dst,a))
        elif isinstance(ins,ir.IRRet): out.append(ir.IRRet([resolve(v) for v in ins.values]))
        else: out.append(ins)
    return out
PYEOF

cat > src/luraph_deob/emitter.py <<'PYEOF'
from . import ir
def _fmt_val(v):
    if isinstance(v,str): return repr(v)
    if v is None: return 'nil'
    if isinstance(v,bool): return 'true' if v else 'false'
    return repr(v)
def _fmt_operand(op):
    if op[0]=='IMM': return _fmt_val(op[1])
    if op[0]=='R': return f"R{op[1]}"
    if op[0]=='K': return f"K{op[1]}"
    return 'nil'
def emit(program,header_comment='-- deobfuscated'):
    lines=[header_comment]
    for ins in program:
        if isinstance(ins,ir.IRBin): lines.append(f"{_fmt_operand(ins.dst)} = {_fmt_operand(ins.a)} {ins.op} {_fmt_operand(ins.b)}")
        elif isinstance(ins,ir.IRUn): lines.append(f"{_fmt_operand(ins.dst)} = {ins.op} {_fmt_operand(ins.a)}")
        elif isinstance(ins,ir.IRMove): lines.append(f"{_fmt_operand(ins.dst)} = {_fmt_operand(ins.src)}")
        elif isinstance(ins,ir.IRLoadK): lines.append(f"{_fmt_operand(ins.dst)} = K{ins.kidx}")
        elif isinstance(ins,ir.IRLoadI): lines.append(f"{_fmt_operand(ins.dst)} = {_fmt_val(ins.value)}")
        elif isinstance(ins,ir.IRCall):
            args=', '.join(_fmt_operand(a) for a in ins.args); lines.append(f"{_fmt_operand(ins.dst)} = {_fmt_operand(ins.func)}({args})")
        elif isinstance(ins,ir.IRJump): lines.append(f"goto L{ins.target}")
        elif isinstance(ins,ir.IRJumpIf): lines.append(f"if {_fmt_operand(ins.cond)} then goto L{ins.target} end")
        elif isinstance(ins,ir.IRRet): lines.append('return '+', '.join(_fmt_operand(v) for v in ins.values))
        else: lines.append(f"-- unhandled {ins!r}")
    return '\n'.join(lines)+'\n'
PYEOF

cat > src/luraph_deob/core.py <<'PYEOF'
from .parser import parse
from .lua_eval import Evaluator
from . import extract,ast_nodes as A
from .handlers import build_handlers
from .lifter import lift
from .optimize import optimize
from .emitter import emit

def _run_once(src):
    ast=parse(src); ev=Evaluator(); report=[]; chunks=[]
    candidates=[extract.analyze_loop(n) for n in extract.walk(ast) if isinstance(n,A.While)]
    candidates=[x for x in candidates if x]
    if not candidates: return None,["no VM loop candidates found"]
    for idx,info in enumerate(candidates):
        code=extract.find_local_table(ast,info['code_table'],ev)
        consts=extract.find_local_table(ast,info['const_table'],ev) if info['const_table'] else {}
        if not code:
            report.append(f"vm#{idx}: code table {info['code_table']!r} not found"); continue
        seq=[code[k] for k in sorted(code)]
        handlers=build_handlers(info)
        report.append(f"vm#{idx}: {len(seq)} instrs, {len(handlers)} handlers -> {sorted(handlers)}")
        program=optimize(lift(info,seq,consts or {},handlers),consts or {})
        chunks.append(emit(program,f"-- vm#{idx} deobfuscated"))
    return ('\n'.join(chunks)+'\n' if chunks else None),report

def deobfuscate(src,verbose=False,rounds=1):
    report=[]; current=src; best=None
    for r in range(max(1,int(rounds))):
        try: out,rep=_run_once(current)
        except Exception as exc:
            report.append(f"[round {r+1}] parser/analysis error: {type(exc).__name__}: {exc}")
            break
        report.extend(f"[round {r+1}] {line}" for line in rep)
        if out is None or out==current: break
        best=out; current=out
    return (best if best is not None else src),report

def deobfuscate_file(path,verbose=False,rounds=1):
    with open(path,'r',encoding='utf-8',errors='replace') as f: return deobfuscate(f.read(),verbose,rounds)
PYEOF

cat > src/luraph_deob/__main__.py <<'PYEOF'
import argparse,sys
from .core import deobfuscate
def main(argv=None):
    ap=argparse.ArgumentParser(prog='luraph_deob',description='Luraph v15.2 deobfuscator')
    ap.add_argument('input',help='input .lua file (or - for stdin)')
    ap.add_argument('-o','--output',default=None)
    ap.add_argument('--rounds',type=int,default=1)
    ap.add_argument('-v','--verbose',action='store_true')
    args=ap.parse_args(argv)
    src=sys.stdin.read() if args.input=='-' else open(args.input,'r',encoding='utf-8',errors='replace').read()
    out,report=deobfuscate(src,args.verbose,args.rounds)
    if args.verbose or not args.output:
        for line in report: print('[deob]',line,file=sys.stderr)
    if args.output:
        with open(args.output,'w',encoding='utf-8') as f: f.write(out)
        print(f"[deob] wrote {args.output} ({len(out)} bytes)",file=sys.stderr)
    else: sys.stdout.write(out)
    return 0
if __name__=='__main__': raise SystemExit(main())
PYEOF

cat > tests/fixture_vm.lua <<'LUAEOF'
-- Mini Luraph-style VM: computes 1+2+3 and returns 6.
local consts = { [1] = 1, [2] = 2, [3] = 3 }
local bytecode = {
  1 + 0*16 + 1*1024,
  1 + 1*16 + 2*1024,
  2 + 0*16 + 1*1024,
  1 + 1*16 + 3*1024,
  2 + 0*16 + 1*1024,
  3 + 0*16 + 0*1024,
}
local regs = {}
local pc = 1
while pc <= #bytecode do
  local instr = bytecode[pc]
  pc = pc + 1
  local op = instr % 16
  local a = math.floor(instr / 16) % 64
  local b = math.floor(instr / 1024) % 64
  if op == 1 then
    regs[a] = consts[b]
  elseif op == 2 then
    regs[a] = regs[a] + regs[b]
  elseif op == 3 then
    return regs[a]
  end
end
LUAEOF

cat > tests/run_tests.py <<'PYEOF'
import os,sys
sys.path.insert(0,os.path.join(os.path.dirname(__file__),'..','src'))
from luraph_deob import deobfuscate_file
def main():
    fixture=os.path.join(os.path.dirname(__file__),'fixture_vm.lua')
    out,report=deobfuscate_file(fixture,verbose=True,rounds=2)
    print('--- report ---')
    for line in report: print(line)
    print('--- output ---'); print(out)
    assert 'return 6' in out, 'expected folded return 6'
    print('OK')
if __name__=='__main__': main()
PYEOF

cat > README.md <<'MDEOF'
# luraph_deob — Luraph v15.2 deobfuscator

Pipeline: lexer, parser, constant evaluator, VM-loop extractor, handler classifier,
IR lifting, constant folding, and Lua-like output emission.

## Run

    PYTHONPATH=src python3 -m luraph_deob input.lua -o output.lua --rounds 2
    python3 tests/run_tests.py

## Rounds

The pipeline repeats up to N times. It keeps the last successful output and stops
when no further VM loop is found; a later unsuccessful pass never discards a
previous successful result.

## GitHub Action

Run the manual deobfuscate workflow. Supply a raw URL to a Lua input and a
round count. The workflow uploads the output and diagnostic log as an artifact.

## Scope

This is a structural VM-pattern prototype, not a universal Luraph unpacker.
Unsupported handler forms are skipped rather than guessed. Extend handlers.py
and extract.py as additional VM layouts are understood.
MDEOF

cat > .github/workflows/deobf.yml <<'YAMLEOF'
name: deobfuscate
on:
  workflow_dispatch:
    inputs:
      url:
        description: "Raw URL of the obfuscated Lua file"
        required: true
        type: string
      rounds:
        description: "Devirtualization rounds"
        required: false
        default: "2"
        type: string
permissions:
  contents: read
jobs:
  run:
    runs-on: ubuntu-latest
    timeout-minutes: 10
    steps:
      - name: checkout
        uses: actions/checkout@v4
      - name: setup python
        uses: actions/setup-python@v5
        with:
          python-version: "3.11"
      - name: fetch input
        env:
          RAW_URL: ${{ github.event.inputs.url }}
        run: |
          set -euo pipefail
          mkdir -p work
          curl --fail --location --silent --show-error --max-time 60 "$RAW_URL" -o work/input.lua
          test -s work/input.lua
          echo "Downloaded $(wc -c < work/input.lua) bytes"
      - name: deobfuscate
        env:
          ROUNDS: ${{ github.event.inputs.rounds }}
        run: |
          set -euo pipefail
          export PYTHONPATH="$GITHUB_WORKSPACE/src"
          python -m luraph_deob work/input.lua -o work/deobfuscated.lua --rounds "${ROUNDS:-2}" -v 2> work/deobf.log
          cat work/deobf.log
      - name: upload artifact
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: deobfuscated
          path: |
            work/deobfuscated.lua
            work/deobf.log
          if-no-files-found: warn
YAMLEOF

chmod +x gen.sh
echo "[gen] rebuilt: luraph_deob + tests + workflow"
