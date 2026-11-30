#!/usr/bin/env python3
"""Loopback-only DMG server with explicit Range/ignore modes and byte receipts."""
import argparse
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
from pathlib import Path
import re
from urllib.parse import unquote, urlsplit

parser = argparse.ArgumentParser()
parser.add_argument('mode', choices=('range', 'ignore'))
parser.add_argument('artifact', type=Path)
parser.add_argument('name')
parser.add_argument('port_file', type=Path)
parser.add_argument('requests_file', type=Path)
args = parser.parse_args()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def do_GET(self):
        if unquote(urlsplit(self.path).path) != '/' + args.name:
            self.send_error(404)
            return
        size = args.artifact.stat().st_size
        requested = self.headers.get('Range', '')
        start, status, sent = 0, 200, 0
        if requested and args.mode == 'range':
            match = re.fullmatch(r'bytes=(\d+)-', requested)
            if match is None or int(match[1]) >= size:
                self.send_error(416)
                return
            start, status = int(match[1]), 206
        try:
            self.send_response(status)
            self.send_header('Content-Length', str(size - start))
            self.send_header('Accept-Ranges', 'bytes' if args.mode == 'range' else 'none')
            if status == 206:
                self.send_header('Content-Range', f'bytes {start}-{size - 1}/{size}')
            self.end_headers()
            with args.artifact.open('rb') as source:
                source.seek(start)
                while chunk := source.read(128 * 1024):
                    self.wfile.write(chunk)
                    sent += len(chunk)
        except (BrokenPipeError, ConnectionResetError):
            # curl closes an ignored-Range response before retrying from zero.
            pass
        finally:
            with args.requests_file.open('a') as receipt:
                receipt.write(json.dumps({'range': requested, 'status': status, 'bytes': sent}) + '\n')


with HTTPServer(('127.0.0.1', 0), Handler) as server:
    args.port_file.write_text(str(server.server_port))
    server.serve_forever()
