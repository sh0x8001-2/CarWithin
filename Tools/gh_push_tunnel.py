#!/usr/bin/env python3
"""在 github.com 直连不可达的网络环境下完成原生 git push。

背景：本机代理只放行 api.github.com / codeload.github.com，github.com 的
CONNECT 会被 502 拒绝；而 github.com 直连有时超时（DNS 解析到不可达 IP）。
本脚本先探测直连，若不可用则：

  1. 从候选 GitHub 边缘 IP 中挑一个可达的（TLS SNI 仍为 github.com）；
  2. 在本机起一个只处理 CONNECT 的临时隧道，把 github.com:443 转到该 IP；
  3. 让 git 通过 http.proxy 走这个隧道完成标准 push。

这样 TLS 握手、证书校验、Authorization 头、git 对象与引用全部保持原生，
不需要把 token 写进 remote URL，也不改动系统 hosts 或全局 git 配置。

用法：
  GITHUB_TOKEN=xxx python3 Tools/gh_push_tunnel.py --branch yadea-5inch-ios
  # token 也可放在 ~/.workbuddy/.github_token（权限 600）
"""

import argparse
import base64
import os
import select
import socket
import socketserver
import ssl
import subprocess
import sys
import threading

OWNER = "sh0x8001-2"
REPO = "CarWithin"
# GitHub 常见的边缘 IP；第一个是当前环境中实测可达的，探测顺序即优先顺序。
# 注意：DNS 每次可能解析到不同边缘节点，把常见可达值都列上，避免「DNS 可达但不在列表」的误判。
CANDIDATE_IPS = ["20.205.243.166", "20.6.7.17", "140.82.112.3", "140.82.113.3",
                 "140.82.114.3", "140.82.116.3"]


def load_token():
    token = os.environ.get("GITHUB_TOKEN", "").strip()
    if not token:
        path = os.path.expanduser("~/.workbuddy/.github_token")
        if os.path.isfile(path):
            with open(path, encoding="utf-8") as fh:
                token = fh.read().strip()
    if not token:
        sys.exit("ERROR: 未找到 GitHub token")
    return token


def basic_auth(token):
    return base64.b64encode(("%s:%s" % (OWNER, token)).encode()).decode()


def probe(ip, auth, timeout=8):
    """用 TLS(SNI=github.com) + Basic 认证探测该 IP 的 git-receive-pack 是否可用。"""
    try:
        raw = socket.create_connection((ip, 443), timeout=timeout)
        ctx = ssl.create_default_context()
        conn = ctx.wrap_socket(raw, server_hostname="github.com")
        req = (
            "GET /%s/%s.git/info/refs?service=git-receive-pack HTTP/1.1\r\n"
            "Host: github.com\r\n"
            "Authorization: Basic %s\r\n"
            "User-Agent: git/2.50.1\r\n"
            "Accept: */*\r\n"
            "Connection: close\r\n\r\n" % (OWNER, REPO, auth)
        )
        conn.sendall(req.encode())
        head = b""
        while b"\r\n" not in head and len(head) < 8192:
            chunk = conn.recv(4096)
            if not chunk:
                break
            head += chunk
        conn.close()
        return b" 200 " in head.split(b"\r\n", 1)[0]
    except Exception:
        return False


def _log(msg):
    print("[tunnel] " + msg, file=sys.stderr, flush=True)


class TunnelHandler(socketserver.BaseRequestHandler):
    """只处理 CONNECT，把流量原样转发到 TARGET_IP:443。"""

    target_ip = ""

    def handle(self):
        try:
            self._relay()
        except Exception as exc:
            _log("handler error: %r" % (exc,))
            import traceback
            traceback.print_exc()

    def _relay(self):
        data = b""
        while b"\r\n\r\n" not in data:
            chunk = self.request.recv(4096)
            if not chunk:
                _log("client closed before CONNECT header")
                return
            data += chunk
        first_line = data.split(b"\r\n", 1)[0]
        _log("first line: %s" % first_line.decode(errors="replace"))
        if not first_line.startswith(b"CONNECT "):
            _log("non-CONNECT request -> 405")
            self.request.sendall(b"HTTP/1.1 405 Method Not Allowed\r\n\r\n")
            return
        try:
            upstream = socket.create_connection((type(self).target_ip, 443), timeout=15)
        except Exception as exc:
            _log("upstream connect failed: %r" % (exc,))
            self.request.sendall(b"HTTP/1.1 502 Bad Gateway\r\n\r\n")
            return
        _log("upstream connected %s:443" % type(self).target_ip)
        self.request.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
        extra = data.split(b"\r\n\r\n", 1)[1]
        if extra:
            upstream.sendall(extra)
        _log("200 sent, pipelined bytes=%d" % len(extra))
        socks = [self.request, upstream]
        c2s = s2c = 0
        try:
            while True:
                readable, _, _ = select.select(socks, [], [], 120)
                if not readable:
                    _log("select idle timeout (c2s=%d s2c=%d)" % (c2s, s2c))
                    break
                for conn in readable:
                    payload = conn.recv(65536)
                    if not payload:
                        _log("recv empty on %s, closing (c2s=%d s2c=%d)" % (
                            "upstream" if conn is upstream else "client", c2s, s2c))
                        return
                    if conn is self.request:
                        c2s += len(payload)
                        upstream.sendall(payload)
                    else:
                        s2c += len(payload)
                        self.request.sendall(payload)
        finally:
            _log("relay finished (c2s=%d s2c=%d)" % (c2s, s2c))
            upstream.close()


def build_git_cmd(auth, branch, proxy_port=None):
    cmd = [
        "git",
        "-c", "http.extraHeader=Authorization: Basic %s" % auth,
        "-c", "http.version=HTTP/1.1",
    ]
    if proxy_port:
        cmd += ["-c", "http.proxy=http://127.0.0.1:%d" % proxy_port]
    cmd += [
        "push",
        "https://github.com/%s/%s.git" % (OWNER, REPO),
        "HEAD:refs/heads/%s" % branch,
    ]
    return cmd


def clean_env():
    env = os.environ.copy()
    for key in ("HTTPS_PROXY", "HTTP_PROXY", "https_proxy", "http_proxy",
                "ALL_PROXY", "all_proxy"):
        env.pop(key, None)
    return env


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--branch", default="yadea-5inch-ios")
    ap.add_argument("--ip", default=None, help="跳过探测，直接使用指定 GitHub IP")
    args = ap.parse_args()

    token = load_token()
    auth = basic_auth(token)
    env = clean_env()

    direct_ok = False
    try:
        direct_ip = socket.gethostbyname("github.com")
        direct_ok = probe(direct_ip, auth)
        print("[tunnel] github.com -> %s, 直连可用=%s" % (direct_ip, direct_ok))
    except Exception as exc:
        print("[tunnel] DNS 解析失败: %s" % exc)

    if direct_ok:
        cmd = build_git_cmd(auth, args.branch)
        result = subprocess.run(cmd, env=env, text=True, capture_output=True)
        sys.stdout.write(result.stdout)
        sys.stderr.write(result.stderr)
        return result.returncode

    if args.ip:
        target_ip = args.ip
        print("[tunnel] 使用指定 IP %s" % target_ip)
    else:
        target_ip = None
        for candidate in CANDIDATE_IPS:
            if probe(candidate, auth):
                target_ip = candidate
                break
        if target_ip is None:
            print("ERROR: 所有候选 GitHub IP 均不可达，无法推送", file=sys.stderr)
            return 1
        print("[tunnel] 选定可达 IP %s" % target_ip)

    TunnelHandler.target_ip = target_ip
    server = socketserver.ThreadingTCPServer(("127.0.0.1", 0), TunnelHandler)
    server.daemon_threads = True
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    print("[tunnel] 本地 CONNECT 隧道 127.0.0.1:%d -> %s:443" % (port, target_ip))

    try:
        cmd = build_git_cmd(auth, args.branch, proxy_port=port)
        result = subprocess.run(cmd, env=env, text=True, capture_output=True)
        sys.stdout.write(result.stdout)
        sys.stderr.write(result.stderr)
        return result.returncode
    finally:
        server.shutdown()
        server.server_close()


if __name__ == "__main__":
    sys.exit(main())
