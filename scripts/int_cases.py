# Writes highmir/ints/cases.fc. Run it in the root of the repository.
# The reference is independent of the compiler: the unbounded integers of Python.
import random
random.seed(8)
T=[("u8",8,0),("i8",8,1),("u16",16,0),("i16",16,1),("u32",32,0),("i32",32,1),("u64",64,0),("i64",64,1),("usize",64,0)]
OPS=["add.wrap","add.trap","sub.wrap","sub.trap","mul.wrap","mul.trap","div","rem","bit_and","bit_or","bit_xor","shl","shr","lt","le"]
M=2**64
def wrap(v,n,s):
    v%=1<<n
    if s and v>>(n-1): v-=1<<n
    return v
def q(a,b):
    r=abs(a)//abs(b)
    return -r if (a<0)!=(b<0) else r
def run(op,a,b,n,s):
    if op=="lt": return int(a<b)
    if op=="le": return int(a<=b)
    if op in("div","rem"):
        if b==0: return None
        x=q(a,b) if op=="div" else a-q(a,b)*b
        return wrap(x,n,s)
    if op=="bit_and": return wrap(a&b,n,s)
    if op=="bit_or": return wrap(a|b,n,s)
    if op=="bit_xor": return wrap(a^b,n,s)
    if op=="shl": return wrap(a<<b,n,s) if b<200 else 0
    if op=="shr": return a>>min(b,200)
    x={"a":a+b,"s":a-b,"m":a*b}[op[0]]
    w=wrap(x,n,s)
    return None if op.endswith("trap") and w!=x else w
def vals(n,s):
    lo=-(1<<(n-1)) if s else 0; hi=(1<<(n-1))-1 if s else (1<<n)-1
    v=[0,1,2,3,7,hi,hi-1,lo,lo+1,hi//2,hi//2+1,1<<(n//2),(1<<(n//2))-1]
    if s: v+=[-1,-2,-3,-7]
    v+=[random.randint(lo,hi) for _ in range(6)]
    return v
out=[]
for ti,(t,n,s) in enumerate(T):
    for oi,op in enumerate(OPS):
        v=vals(n,s); sh=op in("shl","shr")
        seen=set()
        while len(seen)<10:
            a=random.choice(v); b=random.choice([0,1,3,n-1,n,n+1,63,64,65,200]) if sh else random.choice(v)
            if sh: b=min(b,(1<<n)-1)
            if (a,b) in seen: continue
            seen.add((a,b)); r=run(op,a,b,n,s)
            out.append((ti,oi,a%M,b%M,0 if r is None else r%M,int(r is None)))
for fi,(f,fn,fs) in enumerate(T):
    for ti,(t,n,s) in enumerate(T):
        for a in vals(fn,fs)[:13]:
            w=wrap(a,n,s)
            out.append((100+fi,ti,a%M,0,w%M,int(w!=a)))
assert len(out)<4096

groups={}
for r in out: groups.setdefault(r[0],[]).append(r)
body=""; get=""
for g in sorted(groups):
    k=g if g<100 else g-100+9
    rows=groups[g]
    lines=["%02x%x%016x%016x%016x"%(o,tr,a,b,w) for _,o,a,b,w,tr in rows]
    # The compiler cuts a constant string after 4096 bytes, so a part has 70 cases.
    for p in range(0,len(lines),70):
        body+='func rows%d_%d() string { return "%s" }\n'%(k,p//70,"".join(lines[p:p+70]))
        get+="	if group == %d && part == %d { return rows%d_%d() }\n"%(k,p//70,k,p//70)
with open("highmir/ints/cases.fc","w") as h:
    h.write(("""// Package ints has cases for the integer operations of High-MIR (`highmir/ints/cases.fc`).
//
// scripts/int_cases.py writes this file. The expected results come from the unbounded
// integers of Python, not from this compiler. Patterns are 64-bit: see highmir/int.fc.
package ints pure

// Case of group t < Types: operation Op on type t. Group Types+t: conversion from type t to
// type Op; then Trap says that the value changes.
type Case struct {
	Op   u32
	Trap bool
	A    u64
	B    u64
	Want u64
}

const (
	Types  u32 = 9
	Groups u32 = 18
	Ops    u32 = 15
	Total  u32 = TOTAL
	row    usize = 51
)

func TypeName(i u32) string {
%s	return ""
}

func OpName(i u32, signed bool) string {
%s	if i == 13 { if signed { return "slt" }; return "ult" }
	if signed { return "sle" }
	return "ule"
}

func Signed(i u32) bool { return i == 1 || i == 3 || i == 5 || i == 7 }

func hex(s string, at usize, n usize) u64 {
	var v u64 = 0
	for k := usize(0); k < n && at+k < len(s); k++ {
		c := s[at+k]
		if c >= 'a' { v = v*16 + u64(c-'a') + 10 } else { v = v*16 + u64(c-'0') }
	}
	return v
}

func text(group u32, part usize) string {
%s	return ""
}

func Count(group u32) usize {
	n := usize(0)
	for part := usize(0); part < 4; part++ { n += len(text(group, part)) / row }
	return n
}

func Get(group u32, i usize) Case {
	s := text(group, i/70)
	at := (i %% 70) * row
	return Case{Op: u32(hex(s, at, 2)), Trap: hex(s, at+2, 1) != 0, A: hex(s, at+3, 16), B: hex(s, at+19, 16), Want: hex(s, at+35, 16)}
}

%s"""%("".join('	if i == %d { return "%s" }\n'%(i,t[0]) for i,t in enumerate(T)),"".join('	if i == %d { return "%s" }\n'%(i,o) for i,o in enumerate(OPS[:13])),get,body.rstrip()+"\n")).replace("TOTAL",str(len(out))))
print(len(out))
