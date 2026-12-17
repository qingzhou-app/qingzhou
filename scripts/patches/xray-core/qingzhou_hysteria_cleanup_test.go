package hysteria

import (
	"context"
	go_tls "crypto/tls"
	"io"
	"testing"
	"time"

	"github.com/apernet/quic-go"
	"github.com/xtls/xray-core/common/net"
	"github.com/xtls/xray-core/common/net/cnc"
	"github.com/xtls/xray-core/transport/internet"
)

func TestQingzhouHysteriaCleanupDoesNotDeadlockOnFakePacketConn(t *testing.T) {
	ensureClientManager()

	pr, pw := io.Pipe()
	defer pw.Close()
	defer pr.Close()

	rawConn := cnc.NewConnection(
		cnc.ConnectionOutput(pr),
		cnc.ConnectionInput(pw),
		cnc.ConnectionLocalAddr(&net.TCPAddr{IP: net.IP{127, 0, 0, 1}, Port: 10001}),
		cnc.ConnectionRemoteAddr(&net.TCPAddr{IP: net.IP{127, 0, 0, 1}, Port: 10002}),
		cnc.ConnectionOnClose(pr),
	)
	fakePkt := &internet.FakePacketConn{Conn: rawConn}
	tr := &quic.Transport{Conn: fakePkt}

	// Start quic.Transport's background ReadFrom loop on FakePacketConn (whose
	// underlying cnc.Connection.SetReadDeadline is a no-op).
	dialCtx, cancel := context.WithTimeout(context.Background(), 30*time.Millisecond)
	defer cancel()
	_, _ = tr.Dial(
		dialCtx,
		&net.UDPAddr{IP: net.IP{127, 0, 0, 1}, Port: 10002},
		&go_tls.Config{InsecureSkipVerify: true, NextProtos: []string{"h3"}},
		nil,
	)

	ms := &internet.MemoryStreamConfig{ProtocolName: "hysteria"}
	key := dialerConf{
		Destination:        net.UDPDestination(net.LocalHostIP, 10002),
		MemoryStreamConfig: ms,
	}
	manager.Lock()
	manager.m[key] = &client{
		tr:      tr,
		pktConn: fakePkt,
	}
	manager.Unlock()

	done := make(chan int, 1)
	go func() {
		done <- internet.CloseStreamConnections(ms)
	}()

	select {
	case closed := <-done:
		if closed != 1 {
			t.Fatalf("expected 1 hysteria client closed, got %d", closed)
		}
	case <-time.After(2 * time.Second):
		_ = fakePkt.Close()
		t.Fatal("CloseStreamConnections deadlocked closing quic.Transport over FakePacketConn")
	}
}
