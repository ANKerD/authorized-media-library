import json, os, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit
from hashlib import sha256
HOST='127.0.0.1';PORT=18081;SIZE=1048576;OWNER='batch-benchmark';FOLDER='f'*64
lock=threading.Lock(); events=[]; head_events=[]; remotes={}
revision_headers=os.environ.get('BJORN_FIXTURE_REVISION_HEADERS')=='1'
items=[{'id':sha256(f'batch-{i}'.encode()).hexdigest(),'title':f'Arquivo {i}','folder_id':FOLDER,'server_id':OWNER,'content_type':'text/plain','processing_state':'ready','size':SIZE,'revision':f'{i}:{SIZE}:1','sort_key':f'Lote/Arquivo {i}.txt'} for i in range(1,9)]
index={v['id']:i for i,v in enumerate(items,1)}
class Handler(BaseHTTPRequestHandler):
 def respond(self,obj,code=200):
  payload=json.dumps(obj).encode(); self.send_response(code);self.send_header('Content-Length',str(len(payload)));self.end_headers();self.wfile.write(payload)
 def do_GET(self):
  path=urlsplit(self.path).path
  if path=='/api/library':return self.respond({'server_id':OWNER,'library_name':'Lote','folders':[{'id':FOLDER,'name':'Lote','parent_id':None}], 'media':items})
  if path.startswith('/api/devices/'):
   key=path.split('/')[3];return self.respond({'media_ids':remotes.get(key,[]),'configured':key in remotes})
  if path=='/result':
   with lock: return self.respond(events[:])
  if path=='/head-result':
   with lock: return self.respond(head_events[:])
  if path.startswith('/api/media/'):
   ident=path.split('/')[3];n=index.get(ident)
   if n is None:return self.respond({'error':'unknown media'},404)
   sent=0;start=time.monotonic_ns()
   try:
    self.send_response(200);self.send_header('Content-Length',str(SIZE))
    if revision_headers:
     self.send_header('X-Bjorn-Revision',items[n-1]['revision']);self.send_header('X-Bjorn-Server-ID',OWNER)
    self.end_headers()
    for i in range(32):
     self.wfile.write(bytes([n])*32768);self.wfile.flush();sent+=32768
     if i!=31: time.sleep(.05)
   except (BrokenPipeError,ConnectionResetError): pass
   finally:
    with lock:events.append({'id':n,'start_ns':start,'end_ns':time.monotonic_ns(),'bytes':sent})
   return
  return self.respond({'error':'not found'},404)
 def do_HEAD(self):
  path=urlsplit(self.path).path
  n=index.get(path.split('/')[3]) if path.startswith('/api/media/') else None
  if not revision_headers or n is None:
   self.send_response(404);self.end_headers();return
  with lock: head_events.append({'id':n,'time_ns':time.monotonic_ns()})
  self.send_response(200);self.send_header('Content-Length',str(SIZE));self.send_header('X-Bjorn-Revision',items[n-1]['revision']);self.send_header('X-Bjorn-Server-ID',OWNER);self.end_headers()
 def do_POST(self):
  if self.path=='/reset':
   with lock:events.clear();head_events.clear();remotes.clear()
   return self.respond({'ok':True})
  return self.respond({'error':'not found'},404)
 def do_PUT(self):
  if self.path.startswith('/api/devices/'):
   key=self.path.split('/')[3];remotes[key]=json.loads(self.rfile.read(int(self.headers['Content-Length'])))['media_ids'];return self.respond({'ok':True})
  return self.respond({'error':'not found'},404)
 def log_message(self,*args):pass
ThreadingHTTPServer((HOST,PORT),Handler).serve_forever()
