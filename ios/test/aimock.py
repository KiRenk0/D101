# 界面测试用的模拟模型（OpenAI 兼容）：按系统提示给出车卡、整理、规则要点、模组索引的回复。aimock.py 端口
import json, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
def pick(s, u):
    if '设计一名调查员' in s: return {"name": "林秋", "age": 34, "gender": "男", "occupation": "医生", "residence": "上海", "birthplace": "宁波", "backstory": "战地归来的军医，夜里靠酒入睡。\n信念：能救一个是一个。\n重要之人：失散的弟弟。", "items": ["旧左轮", "药箱"]}
    if '分配技能点' in s: return {"occupation": {"医学": 200, "急救": 60}, "interest": {"射击:手枪": 40}}
    if '索引' in s or 'scenes' in u: return {"scenes": [{"name": "码头", "note": "雾很大"}], "npcs": [{"name": "老周", "note": "看灯人"}], "clues": [{"name": "湿信", "note": "字迹模糊"}]}
    if 'dice' in u and 'target' in u: return {"dice": "2D6", "low": False, "target": 8, "hp": 10, "stats": {"体魄": 2, "机敏": 1}, "skills": {"潜行": 1}, "resources": [{"name": "法力", "max": 5, "rest": "long"}], "summary": "掷 2D6 加修正，达到 8 成功。"}
    if '第七版' in s and 'attrs' in u: return {"name": "王医生", "occupation": "医生", "attrs": {"STR": 50, "CON": 60, "SIZ": 60, "DEX": 55, "APP": 50, "INT": 70, "POW": 65, "EDU": 80}, "skills": {"急救": 70}, "hp": 12}
    return {"name": "阿罗", "age": 25, "class": "战士", "origin": "人类", "level": 3, "hp": 28, "stats": {"力量": 16, "敏捷": 12, "体质": 14, "智力": 10, "感知": 13, "魅力": 8}, "skills": {"运动": 5}, "saves": ["力量"], "weapons": [], "backstory": "边境出身。"}
class H(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def log_message(self, *a): pass
    def out(self, b, kind='application/json'):
        self.send_response(200); self.send_header('Content-Type', kind); self.send_header('Content-Length', str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self): self.out(json.dumps({"data": [{"id": "mock-1"}, {"id": "mock-2"}]}).encode())
    def do_POST(self):
        q = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        text = lambda m: m['content'] if isinstance(m['content'], str) else ''.join(p.get('text', '') for p in m['content'])
        s = '\n'.join(text(m) for m in q['messages'] if m['role'] == 'system'); u = '\n'.join(text(m) for m in q['messages'] if m['role'] != 'system')
        r = '```json\n' + json.dumps(pick(s, u), ensure_ascii=False) + '\n```'
        print(q.get('stream'), s[:40].replace('\n', ' '), '|', u[:40].replace('\n', ' '), flush=True)
        time.sleep(1)
        if not q.get('stream'): return self.out(json.dumps({"choices": [{"message": {"role": "assistant", "content": r}, "finish_reason": "stop"}], "usage": {"prompt_tokens": 9, "completion_tokens": 9}}).encode())
        ev = [{"choices": [{"delta": {"content": r[i:i + 30]}}]} for i in range(0, len(r), 30)] + [{"choices": [{"delta": {}, "finish_reason": "stop"}]}]
        self.out((''.join('data: ' + json.dumps(e) + '\n\n' for e in ev) + 'data: [DONE]\n\n').encode(), 'text/event-stream')
ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])), H).serve_forever()
