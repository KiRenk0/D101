# 把几张手机截图并排拼成一张：sheet.py 名称...
import sys, os
from PIL import Image
d = 'F:/AIcoc/.tools/ios/t/ui/'
ims = [Image.open(d + n + '.png').convert('RGB').resize((320, 480), Image.LANCZOS) for n in sys.argv[1:]]
o = Image.new('RGB', (328 * len(ims) - 8, 480), 'white')
for i, m in enumerate(ims): o.paste(m, (i * 328, 0))
o.save(d + 'sheet.png')
