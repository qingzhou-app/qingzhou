#!/usr/bin/env python3
"""Apply Qingzhou's transport connection-pool cleanup hooks to a pinned xray-core copy."""
import pathlib
import shutil
import sys

root = pathlib.Path(sys.argv[1])
source = pathlib.Path(__file__).resolve().parent / "patches" / "xray-core"

copies = [
    ("qingzhou_transport_cleanup.go", root / "transport" / "internet" / "qingzhou_transport_cleanup.go"),
    ("qingzhou_grpc_cleanup.go", root / "transport" / "internet" / "grpc" / "qingzhou_grpc_cleanup.go"),
    ("qingzhou_grpc_cleanup_test.go", root / "transport" / "internet" / "grpc" / "qingzhou_grpc_cleanup_test.go"),
    ("qingzhou_splithttp_cleanup.go", root / "transport" / "internet" / "splithttp" / "qingzhou_splithttp_cleanup.go"),
    ("qingzhou_hysteria_cleanup.go", root / "transport" / "internet" / "hysteria" / "qingzhou_hysteria_cleanup.go"),
    ("qingzhou_hysteria_cleanup_test.go", root / "transport" / "internet" / "hysteria" / "qingzhou_hysteria_cleanup_test.go"),
]
for src_name, dst in copies:
    shutil.copy2(source / src_name, dst)

# 1) Route hysteria Dial manager initialization through ensureClientManager() so cleanup is race-free.
hy_dialer = root / "transport" / "internet" / "hysteria" / "dialer.go"
hy_text = hy_dialer.read_text()
hy_replacement = "\tensureClientManager()\n"
hy_anchor = (
    "\tinitmanager.Do(func() {\n"
    "\t\tmanager = &clientManager{\n"
    "\t\t\tm: make(map[dialerConf]*client),\n"
    "\t\t}\n"
    "\t\tgo manager.clean()\n"
    "\t})\n"
)
if hy_replacement not in hy_text:
    if hy_text.count(hy_anchor) != 1:
        raise SystemExit("Hysteria dialer changed upstream; review ensureClientManager hook before building")
    hy_text = hy_text.replace(hy_anchor, hy_replacement, 1)

# 1b) Close pktConn BEFORE tr.Close() in client.close() with nil guards.
# quic.Transport.Close() only calls SetReadDeadline(now) and waits on <-listening, which deadlocks
# forever when pktConn wraps cnc.Connection (dialerProxy) whose SetReadDeadline is a no-op.
hy_close_anchor = (
    "func (c *client) close() {\n"
    "\tc.conn.CloseWithError(closeErrCodeOK, \"\")\n"
    "\tc.tr.Close()\n"
    "\tc.pktConn.Close()\n"
    "\tc.conn = nil\n"
    "\tc.tr = nil\n"
    "\tc.pktConn = nil\n"
    "\tc.udpSM = nil\n"
    "}\n"
)
hy_close_replacement = (
    "func (c *client) close() {\n"
    "\tif c.conn != nil {\n"
    "\t\t_ = c.conn.CloseWithError(closeErrCodeOK, \"\")\n"
    "\t}\n"
    "\tif c.pktConn != nil {\n"
    "\t\t_ = c.pktConn.Close()\n"
    "\t}\n"
    "\tif c.tr != nil {\n"
    "\t\t_ = c.tr.Close()\n"
    "\t}\n"
    "\tc.conn = nil\n"
    "\tc.tr = nil\n"
    "\tc.pktConn = nil\n"
    "\tc.udpSM = nil\n"
    "}\n"
)
if hy_close_replacement not in hy_text:
    if hy_text.count(hy_close_anchor) != 1:
        raise SystemExit("Hysteria client.close changed upstream; review pktConn/tr close order before building")
    hy_text = hy_text.replace(hy_close_anchor, hy_close_replacement, 1)

hy_dialer.write_text(hy_text)

# 2) Wake pooled gRPC ClientConn out of TransientFailure / Idle backoff immediately on next dial.
grpc_dialer = root / "transport" / "internet" / "grpc" / "dial.go"
grpc_text = grpc_dialer.read_text()
grpc_anchor = (
    "\tif client, found := globalDialerMap[dialerConf{dest, streamSettings}]; found && client.GetState() != connectivity.Shutdown {\n"
    "\t\treturn client, nil\n"
    "\t}\n"
)
grpc_replacement = (
    "\tif client, found := globalDialerMap[dialerConf{dest, streamSettings}]; found && client.GetState() != connectivity.Shutdown {\n"
    "\t\tif state := client.GetState(); state == connectivity.TransientFailure || state == connectivity.Idle {\n"
    "\t\t\tclient.ResetConnectBackoff()\n"
    "\t\t\tclient.Connect()\n"
    "\t\t}\n"
    "\t\treturn client, nil\n"
    "\t}\n"
)
if grpc_replacement not in grpc_text:
    if grpc_text.count(grpc_anchor) != 1:
        raise SystemExit("gRPC getGrpcClient changed upstream; review backoff reset hook before building")
    grpc_dialer.write_text(grpc_text.replace(grpc_anchor, grpc_replacement, 1))

# 3) Evict pooled transport connections & close xudp when an outbound Handler closes.
handler_path = root / "app" / "proxyman" / "outbound" / "handler.go"
handler_text = handler_path.read_text()
handler_anchor = (
    "func (h *Handler) Close() error {\n"
    "\tcommon.Close(h.mux)\n"
    "\tcommon.Close(h.proxy)\n"
    "\treturn nil\n"
    "}\n"
)
handler_replacement = (
    "func (h *Handler) Close() error {\n"
    "\tcommon.Close(h.mux)\n"
    "\tcommon.Close(h.xudp)\n"
    "\tcommon.Close(h.proxy)\n"
    "\tif h.streamSettings != nil {\n"
    "\t\tinternet.CloseStreamConnections(h.streamSettings)\n"
    "\t}\n"
    "\treturn nil\n"
    "}\n"
)
if "internet.CloseStreamConnections(h.streamSettings)" not in handler_text:
    if handler_text.count(handler_anchor) != 1:
        raise SystemExit("Outbound Handler.Close changed upstream; review transport cleanup hook before building")
    handler_path.write_text(handler_text.replace(handler_anchor, handler_replacement, 1))
