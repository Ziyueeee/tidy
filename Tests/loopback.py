"""Local, synthetic input only. No API key required."""
import json
from http.server import BaseHTTPRequestHandler, HTTPServer

class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        system, user = body['messages']
        if self.path != '/v1/chat/completions' or body['model'] != 'tidy-test' or 'Authorization' in self.headers:
            self.send_error(400)
            return
        if user['content'] == 'Connection test':
            result = 'OK'
        elif user['content'] == '这个 CTA\nhow this works?' and system['content'].startswith('Test translation'):
            result = 'How does this CTA work?\nLooks good.'
        else:
            self.send_error(422)
            return
        data = json.dumps({'choices':[{'message':{'content':result}, 'finish_reason':'stop'}]}).encode()
        self.send_response(200)
        self.send_header('Content-Type','application/json')
        self.send_header('Content-Length',str(len(data)))
        self.end_headers()
        self.wfile.write(data)

HTTPServer(('127.0.0.1', 18367), Handler).serve_forever()
