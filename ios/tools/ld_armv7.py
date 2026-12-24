"""把 clang 生成的 armv7 目标文件链接成 iOS 6 可执行文件，并附上伪签名（越狱设备可运行）。

Windows 上没有能链接 armv7 Mach-O 的现成工具，这里只实现本项目用得到的部分：
非 PIE、非延迟绑定、dyld 压缩绑定信息、LC_MAIN。
用法：python ld_armv7.py -o 输出 -syms 符号表.json -id 标识 [-ent 权限.plist] [-framework 名]... [-l 名]... a.o b.o ...
"""
import hashlib, json, struct, sys, uuid

PAGE, BASE = 0x1000, 0x4000
align = lambda v, a: (v + a - 1) // a * a
name16 = lambda b: b.rstrip(b'\0').decode()


class LinkError(Exception):
    pass


# ---------- 系统库的符号表（由 cache_symbols.py 从手机导出） ----------

class Stubs:
    """各系统库导出的符号。子库的符号算在重新导出它的库上。"""
    def __init__(self, path):
        self.table, self.cache = json.load(open(path, encoding='utf-8')), {}

    def load(self, install):
        if install in self.cache: return self.cache[install]
        self.cache[install] = out = set()
        lib = self.table.get(install)
        if lib is None: raise LinkError('手机上没有 ' + install)
        out.update(lib['symbols'])
        for x in lib['reexports']:
            if x in self.table: out |= self.load(x)
        return out


# ---------- 目标文件 ----------

class Section:
    def __init__(self, obj, seg, name, addr, data, size, al, flags, relocs, r1):
        self.obj, self.seg, self.name, self.addr, self.data, self.size = obj, seg, name, addr, data, size
        self.align, self.flags, self.relocs, self.reserved1, self.out = 1 << al, flags, relocs, r1, 0

    @property
    def type(self): return self.flags & 0xff


class Object:
    def __init__(self, path):
        self.path, self.sections, self.symbols, self.indirect = path, [], [], []
        d = open(path, 'rb').read()
        magic, cpu, _, kind, ncmds = struct.unpack_from('<5I', d)
        if magic != 0xfeedface or cpu != 12 or kind != 1: raise LinkError(path + ' 不是 armv7 目标文件')
        off = 28
        for _ in range(ncmds):
            cmd, size = struct.unpack_from('<II', d, off)
            if cmd == 1:
                for i in range(struct.unpack_from('<I', d, off + 48)[0]):
                    o = off + 56 + i * 68
                    addr, sz, fo, al, ro, nr, fl, r1, _ = struct.unpack_from('<9I', d, o + 32)
                    zero = fl & 0xff in (1, 12)
                    rel = [struct.unpack_from('<II', d, ro + 8 * k) for k in range(nr)]
                    self.sections.append(Section(self, name16(d[o + 16:o + 32]), name16(d[o:o + 16]), addr, None if zero else bytearray(d[fo:fo + sz]), sz, al, fl, rel, r1))
            elif cmd == 2:
                so, n, sto, _ = struct.unpack_from('<4I', d, off + 8)
                for i in range(n):
                    sx, ty, se, de, va = struct.unpack_from('<IBBHI', d, so + 12 * i)
                    e = d.index(b'\0', sto + sx)
                    self.symbols.append((d[sto + sx:e].decode(), ty, se, de, va))
            elif cmd == 11:
                io, n = struct.unpack_from('<II', d, off + 56)
                self.indirect = list(struct.unpack_from('<%dI' % n, d, io))
            off += size
        # Thumb 函数的起始地址；指向它们的指针最低位必须为 1
        self.thumb = {va for _, ty, _, de, va in self.symbols if not ty & 0xe0 and ty & 0xe == 0xe and de & 8}

    def at(self, addr):
        """目标文件内的地址属于哪一节"""
        for s in self.sections:
            if s.addr <= addr < s.addr + s.size: return s
        for s in self.sections:
            if addr == s.addr + s.size: return s
        raise LinkError('%s: 地址 %#x 不在任何节内' % (self.path, addr))


# ---------- Thumb-2 指令中的立即数 ----------

def thumb_branch_get(d, o):
    a, b = struct.unpack_from('<HH', d, o)
    s, j1, j2 = a >> 10 & 1, b >> 13 & 1, b >> 11 & 1
    v = s << 24 | (1 - (j1 ^ s)) << 23 | (1 - (j2 ^ s)) << 22 | (a & 0x3ff) << 12 | (b & 0x7ff) << 1
    return v - (1 << 25) if s else v

def thumb_branch_set(d, o, v):
    if not -(1 << 24) <= v < 1 << 24 or v & 1: raise LinkError('跳转距离超出范围')
    a, b = struct.unpack_from('<HH', d, o)
    s = v >> 24 & 1
    j1, j2 = (1 - (v >> 23 & 1)) ^ s, (1 - (v >> 22 & 1)) ^ s
    struct.pack_into('<HH', d, o, a & 0xf800 | s << 10 | v >> 12 & 0x3ff, b & 0xd000 | j1 << 13 | j2 << 11 | v >> 1 & 0x7ff)

def half_get(d, o, thumb):
    if not thumb:
        w = struct.unpack_from('<I', d, o)[0]
        return w >> 4 & 0xf000 | w & 0xfff
    a, b = struct.unpack_from('<HH', d, o)
    return (a & 0xf) << 12 | (a >> 10 & 1) << 11 | (b >> 12 & 7) << 8 | b & 0xff

def half_set(d, o, thumb, v):
    if not thumb:
        w = struct.unpack_from('<I', d, o)[0]
        struct.pack_into('<I', d, o, w & 0xfff0f000 | (v & 0xf000) << 4 | v & 0xfff)
        return
    a, b = struct.unpack_from('<HH', d, o)
    struct.pack_into('<HH', d, o, a & 0xfbf0 | v >> 12 & 0xf | (v >> 11 & 1) << 10, b & 0x8f00 | (v >> 8 & 7) << 12 | v & 0xff)

def movw_movt_ip(v):
    d = bytearray(struct.pack('<HHHH', 0xf240, 0x0c00, 0xf2c0, 0x0c00))
    half_set(d, 0, True, v & 0xffff); half_set(d, 4, True, v >> 16)
    return bytes(d)


# ---------- 链接 ----------

def uleb(v):
    out = bytearray()
    while True:
        b = v & 0x7f; v >>= 7
        out.append(b | (0x80 if v else 0))
        if not v: return bytes(out)

TEXT_ORDER = ['__text', '__stub', '__const', '__cstring']
DATA_ORDER = ['__nl_symbol_ptr', '__got', '__const', '__cfstring', '__objc_imageinfo']

class Linker:
    def __init__(self, objects, dylibs, syms):
        self.objects, self.dylibs = objects, dylibs
        st = Stubs(syms)
        self.exports = [(i + 1, st.load(d)) for i, d in enumerate(dylibs)]
        self.versions = [st.table[d]['version'] for d in dylibs]
        self.globals, self.commons = {}, {}
        for o in objects:
            for i, (n, ty, se, de, va) in enumerate(o.symbols):
                if ty & 0xe0 or not ty & 1: continue
                if ty & 0xe == 0xe:
                    old = self.globals.get(n)
                    if old is None or (old[2] and not de & 0x80): self.globals[n] = (o, i, bool(de & 0x80))
                    elif not old[2] and not de & 0x80: raise LinkError('重复定义 %s：%s 与 %s' % (n, old[0].path, o.path))
                elif ty & 0xe == 0 and va:
                    self.commons[n] = max(self.commons.get(n, (0, 0)), (va, 1 << (de >> 8 & 0xf)))
        self.commons = {k: v for k, v in self.commons.items() if k not in self.globals}
        self.stubs, self.binds, self.weak, self.missing = {}, [], set(), {}

    def resolve(self, obj, index):
        """返回 (地址, None) 或 (None, 外部符号名)"""
        n, ty, se, de, va = obj.symbols[index]
        if ty & 0xe == 0xe and not (ty & 1 and de & 0x80): return self.sym(obj, index), None
        if ty & 0xe == 2: return va, None
        if n in self.globals: o, i, _ = self.globals[n]; return self.sym(o, i), None
        if n in self.common_at: return self.common_at[n], None
        if n == '__mh_execute_header': return BASE, None
        if de & 0x40: self.weak.add(n)
        return None, n

    def sym(self, obj, index):
        n, ty, se, de, va = obj.symbols[index]
        s = obj.sections[se - 1]
        return va - s.addr + s.out | (1 if de & 8 else 0)

    def layout(self):
        groups = {'__TEXT': {}, '__DATA': {}}
        seen_info = False
        for o in self.objects:
            for s in o.sections:
                if s.seg in ('__LLVM', '__DWARF', '__LD') or s.seg not in groups: continue
                if s.name == '__objc_imageinfo':      # 整个程序只能有一份
                    if seen_info: s.dropped = True; continue
                    seen_info = True
                groups[s.seg].setdefault(s.name, []).append(s)
        # 需要桩的外部函数
        for o in self.objects:
            for s in o.sections:
                if s.seg not in groups: continue
                for a, b in s.relocs:
                    if not a >> 31 and b >> 28 in (5, 6) and b >> 27 & 1:
                        n, ty, _, de, va = o.symbols[b & 0xffffff]
                        if ty & 0xe == 0 and n not in self.globals: self.stubs.setdefault(n, len(self.stubs))
                        if de & 0x40: self.weak.add(n)
        self.out = []                               # (段, 节名, 地址, 大小, 标志, 对齐, 数据来源)
        addr = BASE + self.header_room
        order = lambda pref: lambda k: (pref.index(k) if k in pref else len(pref), k)

        def place(seg, name, parts):
            nonlocal addr
            al = max(p.align for p in parts)
            addr = align(addr, al); start = addr
            for p in parts: addr = align(addr, p.align); p.out = addr; addr += p.size
            fl = parts[0].flags
            if fl & 0xff in (6, 7, 8): fl &= ~0xff
            self.out.append([seg, name, start, addr - start, fl, al, parts])

        text = groups['__TEXT']
        for name in sorted(text, key=order(TEXT_ORDER)):
            place('__TEXT', name, text[name])
            if name == '__text':
                self.code = (self.out[-1][2], addr)
                addr = align(addr, 4); self.entry_at = addr; addr += 8
                self.stub_at = addr; addr += 12 * len(self.stubs)
                self.out.append(['__TEXT', '__stub', self.entry_at, addr - self.entry_at, 0x80000400, 4, None])
        self.text_end = addr = align(addr, PAGE)
        self.data_at = addr
        self.ptr_at = addr; addr += 4 * len(self.stubs)
        if self.stubs: self.out.append(['__DATA', '__la_ptr', self.ptr_at, 4 * len(self.stubs), 0, 4, None])
        data = groups['__DATA']
        zero = lambda k: data[k][0].data is None
        for name in sorted((k for k in data if not zero(k)), key=order(DATA_ORDER)): place('__DATA', name, data[name])
        self.data_file_end = addr
        for name in sorted(k for k in data if zero(k)): place('__DATA', name, data[name])
        self.common_at = {}
        if self.commons:
            addr = align(addr, 16); start = addr
            for n, (size, al) in sorted(self.commons.items()): addr = align(addr, al); self.common_at[n] = addr; addr += size
            self.out.append(['__DATA', '__common', start, addr - start, 1, 16, None])
        self.data_end = addr

    def bind(self, at, name, addend, where):
        if at < self.data_at: raise LinkError('%s：只读段里引用了外部符号 %s' % (where, name))
        self.binds.append((name, at, addend))

    def relocate(self):
        for o in self.objects:
            for s in o.sections:
                if s.seg not in ('__TEXT', '__DATA') or s.data is None or getattr(s, 'dropped', False): continue
                if s.type == 6: self.pointers(o, s)
                i = 0
                while i < len(s.relocs):
                    a, b = s.relocs[i]; i += 1
                    scattered = a >> 31
                    if scattered: at, kind, length, pcrel, value = a & 0xffffff, a >> 24 & 0xf, a >> 28 & 3, a >> 30 & 1, b; ext = 0
                    else: at, kind, length, pcrel, ext, value = a, b >> 28, b >> 25 & 3, b >> 24 & 1, b >> 27 & 1, b & 0xffffff
                    pair = None
                    if kind in (2, 3, 8, 9): pair = s.relocs[i]; i += 1
                    try: self.fix(o, s, at, kind, length, pcrel, ext, scattered, value, pair)
                    except LinkError as e: raise LinkError('%s %s+%#x：%s' % (o.path, s.name, at, e))

    def moved(self, o, addr, value, scattered):
        """目标文件里的地址换算成最终地址"""
        t = o.at(value) if scattered else o.sections[value - 1]
        if getattr(t, 'dropped', False): raise LinkError('引用了被合并掉的节')
        return (addr - t.addr + t.out) & 0xffffffff

    def pointers(self, o, s):
        for k in range(s.size // 4):
            ix = o.indirect[s.reserved1 + k]
            if ix & 0xc0000000: continue            # 局部符号，由普通重定位处理
            v, ext = self.resolve(o, ix)
            if ext: struct.pack_into('<I', s.data, 4 * k, 0); self.bind(s.out + 4 * k, ext, 0, o.path)
            else: struct.pack_into('<I', s.data, 4 * k, v)

    def offset(self, v, old):
        """符号地址加偏移。目标是 Thumb 代码时，两边可能都带着标记位，只能算一次"""
        code = self.code[0] <= v < self.code[1]
        return v + (old & ~1 if code and v & old & 1 else old)

    def fix(self, o, s, at, kind, length, pcrel, ext, scattered, value, pair):
        d, here = s.data, s.out + at
        if kind == 0:
            if length != 2 or pcrel: raise LinkError('不支持的 VANILLA 重定位')
            old = struct.unpack_from('<I', d, at)[0]
            if ext:
                v, name = self.resolve(o, value)
                if name: struct.pack_into('<I', d, at, 0); return self.bind(here, name, old - (1 << 32) if old >> 31 else old, o.path)
                new = self.offset(v, old)
            else: new = self.moved(o, old, value, scattered) | (old & ~1 in o.thumb)
            struct.pack_into('<I', d, at, new & 0xffffffff)
        elif kind in (2, 3):
            old = struct.unpack_from('<I', d, at)[0]
            minus = pair[1]
            new = old + (self.moved(o, value, value, True) - value) - (self.moved(o, minus, minus, True) - minus)
            struct.pack_into('<I', d, at, new & 0xffffffff)
        elif kind == 6:
            disp = thumb_branch_get(d, at)
            blx = struct.unpack_from('<H', d, at + 2)[0] & 0xd000 == 0xc000
            if blx: raise LinkError('目标文件里不应有 blx')
            target = s.addr + at + 4 + disp
            if ext:
                v, name = self.resolve(o, value)
                v = (self.stub_at + 12 * self.stubs[name] | 1 if name else v) + target
            else: v = self.moved(o, target, value, scattered) | 1
            if not v & 1: raise LinkError('跳转目标不是 Thumb 代码')
            thumb_branch_set(d, at, (v & ~1) - here - 4)
        elif kind in (8, 9):
            high, thumb = length & 1, length >> 1 & 1
            mine, other = half_get(d, at, thumb), pair[0] & 0xffff
            old = mine << 16 | other if high else other << 16 | mine
            if kind == 9:
                minus = pair[1]
                new = old + (self.moved(o, value, value, True) - value) - (self.moved(o, minus, minus, True) - minus)
                if value in o.thumb and not (old - value + minus) & 1: new += 1
            elif ext:
                v, name = self.resolve(o, value)
                if name: raise LinkError('代码里直接引用了外部符号 ' + name)
                new = self.offset(v, old)
            else: new = self.moved(o, old, value, scattered) | (old & ~1 in o.thumb)
            half_set(d, at, thumb, new >> 16 & 0xffff if high else new & 0xffff)
        else: raise LinkError('不支持的重定位类型 %d' % kind)

    def ordinal(self, name):
        for i, names in self.exports:
            if name in names: return i
        self.missing[name] = 1
        return 1

    def bind_info(self):
        out = bytearray(b'\x51')
        cur, last = None, 0      # 附加偏移在换符号后仍然有效，不会自动清零
        for name, at, addend in sorted(self.binds, key=lambda b: (b[0], b[2], b[1])):
            if name != cur:
                k = self.ordinal(name)
                out += bytes([0x10 | k]) if k < 16 else b'\x20' + uleb(k)
                out += bytes([0x40 | (1 if name in self.weak else 0)]) + name.encode() + b'\0'
                cur = name
            if addend != last:
                out += b'\x60' + sleb(addend); last = addend
            out += b'\x72' + uleb(at - self.data_at) + b'\x90'      # 段 2 = __DATA
        out += b'\0'
        return bytes(out) + b'\0' * (-len(out) % 4)

    def link(self, ident, entitlements):
        self.header_room = 0x1000
        self.layout()
        self.relocate()
        for n, k in self.stubs.items(): self.binds.append((n, self.ptr_at + 4 * k, 0))
        if '_main' not in self.globals: raise LinkError('缺少 main')
        o, i, _ = self.globals['_main']
        image = bytearray(self.data_file_end - BASE)
        put = lambda at, b: image.__setitem__(slice(at - BASE, at - BASE + len(b)), b)
        put(self.entry_at, struct.pack('<II', 0xe51ff004, self.sym(o, i)))              # ARM：ldr pc, [pc, #-4]
        for n, k in self.stubs.items(): put(self.stub_at + 12 * k, movw_movt_ip(self.ptr_at + 4 * k) + struct.pack('<HH', 0xf8dc, 0xf000))
        for seg, name, at, size, fl, al, parts in self.out:
            for p in parts or []:
                if p.data is not None: put(p.out, bytes(p.data))
        bind = self.bind_info()
        if self.missing: raise LinkError('找不到这些符号：\n  ' + '\n  '.join(sorted(self.missing)))
        image += b'\0' * (-len(image) % PAGE)
        link_off = len(image)
        strtab = b' \0\0\0'
        body = bind + strtab
        body += b'\0' * (-len(body) % 16)
        sign_off = link_off + len(body)
        sign_size = signature_size(sign_off, ident, entitlements)
        link_size = len(body) + sign_size

        cmds = []
        def segment(name, vm, vmsize, off, size, prot, secs):
            c = struct.pack('<16s8I', name.encode(), vm, vmsize, off, size, prot, prot, len(secs), 0)
            for sg, n, at, sz, fl, al, _ in secs:
                c += struct.pack('<16s16s9I', n.encode(), sg.encode(), at, sz, 0 if fl & 0xff in (1, 12) else at - BASE, al.bit_length() - 1, 0, 0, fl, 0, 0)
            cmds.append(struct.pack('<II', 1, len(c) + 8) + c)
        segment('__PAGEZERO', 0, BASE, 0, 0, 0, [])
        segment('__TEXT', BASE, self.text_end - BASE, 0, self.text_end - BASE, 5, [x for x in self.out if x[0] == '__TEXT'])
        data_vm = align(self.data_end - self.data_at, PAGE)
        segment('__DATA', self.data_at, data_vm, self.data_at - BASE, link_off - (self.data_at - BASE), 3, [x for x in self.out if x[0] == '__DATA'])
        segment('__LINKEDIT', self.data_at + data_vm, align(link_size, PAGE), link_off, link_size, 1, [])
        cmds.append(struct.pack('<12I', 0x80000022, 48, 0, 0, link_off, len(bind), 0, 0, 0, 0, 0, 0))
        cmds.append(struct.pack('<6I', 2, 24, link_off + len(bind), 0, link_off + len(bind), len(strtab)))
        cmds.append(struct.pack('<20I', 11, 80, *[0] * 18))
        text = lambda cmd, s, pre=b'': (lambda c: struct.pack('<II', cmd, len(c) + 8) + c)((lambda b: b + b'\0' * (-len(b) % 4))(struct.pack('<I', 12 + len(pre)) + pre + s.encode() + b'\0'))
        cmds.append(text(14, '/usr/lib/dyld'))
        cmds.append(struct.pack('<II', 27, 24) + uuid.uuid5(uuid.NAMESPACE_DNS, hashlib.sha1(image).hexdigest()).bytes)
        cmds.append(struct.pack('<4I', 0x25, 16, 6 << 16, 6 << 16 | 1 << 8))
        cmds.append(struct.pack('<IIQQ', 0x80000028, 24, self.entry_at - BASE, 0))
        # 版本号必须是真的：UIKit 据此判断程序按哪一代系统编写，过低时不给多任务，退到后台就被结束
        for d, v in zip(self.dylibs, self.versions): cmds.append(text(12, d, struct.pack('<3I', 2, *v)))
        cmds.append(struct.pack('<4I', 29, 16, sign_off, sign_size))
        blob = b''.join(cmds)
        if 28 + len(blob) > self.header_room: raise LinkError('加载命令过长')
        put(BASE, struct.pack('<7I', 0xfeedface, 12, 9, 2, len(cmds), len(blob), 0x85) + blob)
        whole = bytes(image) + body
        return whole + sign(whole, ident, entitlements, sign_size)

    def map(self):
        rows = []
        for o in self.objects:
            for i, (n, ty, se, de, va) in enumerate(o.symbols):
                if ty & 0xe0 == 0 and ty & 0xe == 0xe and o.sections[se - 1].name == '__text': rows.append((self.sym(o, i) & ~1, n))
        return ''.join('%08x %s\n' % r for r in sorted(rows))


def sleb(v):
    out = bytearray()
    while True:
        b = v & 0x7f; v >>= 7
        done = (v == 0 and not b & 0x40) or (v == -1 and b & 0x40)
        out.append(b if done else b | 0x80)
        if done: return bytes(out)


# ---------- 伪签名 ----------

def blob(magic, body): return struct.pack('>II', magic, 8 + len(body)) + body
def requirements(): return blob(0xfade0c01, struct.pack('>I', 0))

def directory(data, ident, special):
    sha = lambda b: hashlib.sha1(b).digest()
    idb = ident.encode() + b'\0'
    pages = [data[i:i + PAGE] for i in range(0, len(data), PAGE)]
    hash_off = 44 + len(idb) + 20 * len(special)
    head = struct.pack('>7IBBBBI', 0x20001, 2, hash_off, 44, len(special), len(pages), len(data), 20, 1, 0, 12, 0)
    return blob(0xfade0c02, head + idb + b''.join(special) + b''.join(map(sha, pages)))

def signature_size(limit, ident, ent):
    n = -(-limit // PAGE)
    size = 12 + 8 * 3 + 44 + len(ident.encode()) + 1 + 20 * (5 + n) + len(requirements()) + 8 + len(ent)
    return align(size, 16)

def sign(data, ident, ent, size):
    sha = lambda b: hashlib.sha1(b).digest()
    req, en = requirements(), blob(0xfade7171, ent)
    cd = directory(data, ident, [sha(en), b'\0' * 20, b'\0' * 20, sha(req), b'\0' * 20])     # -5 权限 … -1 Info.plist
    parts, off, index, body = [(0, cd), (2, req), (5, en)], 12 + 24, b'', b''
    for k, p in parts: index += struct.pack('>II', k, off + len(body)); body += p
    out = struct.pack('>III', 0xfade0cc0, off + len(body), len(parts)) + index + body
    return out + b'\0' * (size - len(out))


def main(argv):
    out = syms = ident = None; ent = b''; libs = []; objs = []; mapfile = None
    it = iter(argv)
    for a in it:
        if a == '-o': out = next(it)
        elif a == '-syms': syms = next(it)
        elif a == '-id': ident = next(it)
        elif a == '-ent': ent = open(next(it), 'rb').read()
        elif a == '-map': mapfile = next(it)
        elif a == '-framework': n = next(it); libs.append('/System/Library/Frameworks/%s.framework/%s' % (n, n))
        elif a == '-l': libs.append('/usr/lib/' + next(it))
        else: objs.append(a)
    try:
        ld = Linker([Object(p) for p in objs], libs, syms)
        data = ld.link(ident, ent)
    except LinkError as e:
        sys.exit('链接失败：%s' % e)
    open(out, 'wb').write(data)
    if mapfile: open(mapfile, 'w', encoding='utf-8').write(ld.map())
    print('已生成 %s（%d KB，外部符号 %d 个）' % (out, len(data) // 1024, len({b[0] for b in ld.binds})))


if __name__ == '__main__':
    main(sys.argv[1:])
