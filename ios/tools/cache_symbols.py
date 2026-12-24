"""从手机的系统库缓存导出真实的符号表，供 ld_armv7.py 使用。
用法：python cache_symbols.py dyld_shared_cache_armv7 输出.json"""
import json, mmap, struct, sys

def main(src, dst):
    f = open(src, 'rb'); d = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
    if not d[:16].startswith(b'dyld_v1'): sys.exit('不是系统库缓存')
    map_off, map_n, img_off, img_n = struct.unpack_from('<4I', d, 16)
    maps = [struct.unpack_from('<QQQ', d, map_off + 32 * i) for i in range(map_n)]
    def at(addr):
        for a, size, off in maps:
            if a <= addr < a + size: return addr - a + off
        raise ValueError(hex(addr))
    text = lambda o: d[o:d.find(b'\0', o)].decode()
    out = {}
    for i in range(img_n):
        addr, _, _, path_off, _ = struct.unpack_from('<QQQII', d, img_off + 32 * i)
        name, h = text(path_off), at(addr)
        syms, subs, version = set(), [], [1 << 16, 1 << 16]
        off = h + 28
        for _ in range(struct.unpack_from('<I', d, h + 16)[0]):
            cmd, size = struct.unpack_from('<II', d, off)
            if cmd == 0x8000001f: subs.append(text(off + struct.unpack_from('<I', d, off + 8)[0]))
            elif cmd == 13: name, version = text(off + struct.unpack_from('<I', d, off + 8)[0]), list(struct.unpack_from('<2I', d, off + 16))
            elif cmd == 2:
                so, n, sto, _ = struct.unpack_from('<4I', d, off + 8)
                for k in range(n):
                    sx, ty, _, _, _ = struct.unpack_from('<IBBHI', d, so + 12 * k)
                    if ty & 1 and not ty & 0xf0 and ty & 0xe: syms.add(text(sto + sx))
            off += size
        out[name] = {'symbols': sorted(syms), 'reexports': subs, 'version': version}
    json.dump(out, open(dst, 'w', encoding='utf-8'))
    print('库 %d 个，符号 %d 个' % (len(out), sum(len(x['symbols']) for x in out.values())))

main(*sys.argv[1:])
