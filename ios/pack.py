"""把编译好的程序打包成 .app 和 .deb。用法：python ios/pack.py [app|drive]。drive 为带界面测试工具的版本，不放进 release。"""
import gzip, hashlib, io, plistlib, sys, tarfile, time, types
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
OUT = ROOT / '.tools/ios/out'
from PIL import Image  # noqa: E402

# 图标的画法与另外两端共用；那个脚本后半段会直接改写安卓和 Windows 的图标，只取前面的函数
icons = ROOT / 'scripts/make_icons.py'
art = types.SimpleNamespace()
scope = {'__file__': str(icons)}
exec(compile(icons.read_text(encoding='utf8').split('\n(ROOT / "build")')[0], str(icons), 'exec'), scope)
art.die, art.BG = scope['die'], scope['BG']

VERSION = (HERE / 'app/version.txt').read_text().strip()
kind = sys.argv[1] if len(sys.argv) > 1 else 'app'


def png(im, *size):
    b = io.BytesIO()
    im.convert('RGB').resize(size, Image.Resampling.LANCZOS).save(b, 'PNG', optimize=True)
    return b.getvalue()


def splash():
    """启动画面：与首页同色的底和一枚淡淡的骰子。"""
    im = Image.new('RGB', (640, 960), (203, 184, 145))
    bar = Image.new('RGB', (640, 88), (93, 53, 32))
    im.paste(bar, (0, 40))
    im.paste((0, 0, 0), (0, 0, 640, 40))
    im.paste((22, 22, 22), (0, 862, 640, 960))
    return im


files = {}
info = {
    'CFBundleIdentifier': 'com.aicoc.app', 'CFBundleExecutable': 'D101', 'CFBundleName': 'D101', 'CFBundleDisplayName': 'D101', 'CFBundlePackageType': 'APPL', 'CFBundleInfoDictionaryVersion': '6.0',
    'CFBundleShortVersionString': VERSION, 'CFBundleVersion': VERSION, 'CFBundleDevelopmentRegion': 'zh_CN', 'CFBundleLocalizations': ['zh_CN', 'zh-Hans'], 'MinimumOSVersion': '6.0', 'LSRequiresIPhoneOS': True,
    'CFBundleSupportedPlatforms': ['iPhoneOS'], 'UIDeviceFamily': [1], 'UIRequiredDeviceCapabilities': ['armv7'], 'DTPlatformName': 'iphoneos', 'DTSDKName': 'iphoneos6.1',
    'CFBundleIconFiles': ['Icon.png', 'Icon@2x.png', 'Icon-Small.png', 'Icon-Small@2x.png'],
    'CFBundleIcons': {'CFBundlePrimaryIcon': {'CFBundleIconFiles': ['Icon.png', 'Icon@2x.png', 'Icon-Small.png', 'Icon-Small@2x.png'], 'UIPrerenderedIcon': False}},
    'UIStatusBarStyle': 'UIStatusBarStyleBlackOpaque', 'UISupportedInterfaceOrientations': ['UIInterfaceOrientationPortrait'], 'UILaunchImageFile': 'Default',
    'CFBundleURLTypes': [{'CFBundleURLName': 'com.aicoc.app', 'CFBundleURLSchemes': ['aicoc']}],
    'CFBundleDocumentTypes': [{'CFBundleTypeName': '角色卡、模组与备份', 'CFBundleTypeRole': 'Viewer', 'LSHandlerRank': 'Alternate', 'LSItemContentTypes': [
        'public.plain-text', 'public.json', 'com.aicoc.json', 'com.aicoc.st', 'com.adobe.pdf', 'org.openxmlformats.wordprocessingml.document', 'org.openxmlformats.spreadsheetml.sheet', 'public.zip-archive', 'com.pkware.zip-archive', 'public.png',
        'net.daringfireball.markdown']}],
    'UTImportedTypeDeclarations': [
        {'UTTypeIdentifier': 'com.aicoc.json', 'UTTypeDescription': 'JSON', 'UTTypeConformsTo': ['public.data'], 'UTTypeTagSpecification': {'public.filename-extension': ['json'], 'public.mime-type': ['application/json']}},
        {'UTTypeIdentifier': 'com.aicoc.st', 'UTTypeDescription': '骰子角色卡', 'UTTypeConformsTo': ['public.data'], 'UTTypeTagSpecification': {'public.filename-extension': ['st']}},
        {'UTTypeIdentifier': 'net.daringfireball.markdown', 'UTTypeDescription': 'Markdown', 'UTTypeConformsTo': ['public.data'], 'UTTypeTagSpecification': {'public.filename-extension': ['md', 'markdown']}}],
}
files['Info.plist'] = plistlib.dumps(info, fmt=plistlib.FMT_BINARY)
files['PkgInfo'] = b'APPL????'
icon = art.die(0.80, art.BG)
for name, size in {'Icon.png': 57, 'Icon@2x.png': 114, 'Icon-Small.png': 29, 'Icon-Small@2x.png': 58}.items():
    files[name] = png(icon, size, size)
files['Default.png'] = png(splash(), 320, 480)
files['Default@2x.png'] = png(splash(), 640, 960)
for f in sorted((ROOT / 'shared/data').iterdir()):
    files[f'data/{f.name}'] = f.read_bytes()
files['data/cacert.pem'] = (ROOT / '.tools/ios/dl/cacert.pem').read_bytes()
files['licenses.txt'] = (HERE / 'app/licenses.txt').read_bytes()
files['D101'] = (OUT / kind).read_bytes()


def tgz(entries, dirs):
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode='w', format=tarfile.GNU_FORMAT) as t:
        def add(name, data=None, mode=0o644):
            i = tarfile.TarInfo(name)
            i.uname, i.gname, i.mtime, i.mode = 'root', 'wheel', int(time.time()), mode
            if data is None:
                i.type, i.mode = tarfile.DIRTYPE, 0o755
                t.addfile(i)
            else:
                i.size = len(data)
                t.addfile(i, io.BytesIO(data))
        for d in dirs:
            add(d)
        for n, (d, m) in entries.items():
            add(n, d, m)
    return gzip.compress(raw.getvalue(), 9)


def ar(members):
    out = b'!<arch>\n'
    for n, d in members:
        out += f'{n:<16}{int(time.time()):<12}{0:<6}{0:<6}{"100644":<8}{len(d):<10}`\n'.encode() + d + (b'\n' if len(d) & 1 else b'')
    return out


app = './Applications/D101.app/'
size = sum(len(d) for d in files.values()) // 1024
control = f'''Package: com.aicoc.app
Name: D101
Version: {VERSION}
Architecture: iphoneos-arm
Description: 跑团桌：AI 主持、角色卡、掷骰与联机
Maintainer: AiCoc
Author: AiCoc
Section: Games
Depends: firmware (>= 6.0)
Installed-Size: {size}
'''.encode()
post = b'#!/bin/sh\nsu mobile -c uicache >/dev/null 2>&1 || uicache >/dev/null 2>&1\nexit 0\n'
data = tgz({app + n: (d, 0o755 if n == 'D101' else 0o644) for n, d in files.items()}, ['./', './Applications/', app, app + 'data/'])
deb = ar([('debian-binary', b'2.0\n'), ('control.tar.gz', tgz({'./control': (control, 0o644), './postinst': (post, 0o755), './postrm': (post, 0o755)}, ['./'])), ('data.tar.gz', data)])
target = (ROOT / 'release' / f'D101-{VERSION}-ios6.deb') if kind == 'app' else OUT / 'drive.deb'
target.write_bytes(deb)
print(target, f'{len(deb) / 1024:.0f} KB', hashlib.sha256(deb).hexdigest())
