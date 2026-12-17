package grpc

import (
	"context"
	"fmt"
	stdnet "net"
	"testing"
	"time"

	"github.com/xtls/xray-core/common/net"
	"github.com/xtls/xray-core/transport/internet"
	"google.golang.org/grpc"
	"google.golang.org/grpc/connectivity"
)

func TestQingzhouGRPCStreamCleanupSelectiveAndGlobal(t *testing.T) {
	defer internet.CloseStreamConnections(nil)

	dest := net.TCPDestination(net.LocalHostIP, net.Port(54321))
	ms1 := &internet.MemoryStreamConfig{
		ProtocolName:     protocolName,
		ProtocolSettings: &Config{ServiceName: "svc-one"},
	}
	ms2 := &internet.MemoryStreamConfig{
		ProtocolName:     protocolName,
		ProtocolSettings: &Config{ServiceName: "svc-two"},
	}

	conn1, err := getGrpcClient(context.Background(), dest, ms1)
	if err != nil {
		t.Fatalf("getGrpcClient(ms1) error: %v", err)
	}
	conn2, err := getGrpcClient(context.Background(), dest, ms2)
	if err != nil {
		t.Fatalf("getGrpcClient(ms2) error: %v", err)
	}
	if conn1 == conn2 {
		t.Fatalf("expected distinct gRPC client connections for distinct MemoryStreamConfig pointers")
	}

	closed := internet.CloseStreamConnections(ms1)
	if closed != 1 {
		t.Fatalf("expected selective cleanup to close 1 connection, got %d", closed)
	}
	if conn1.GetState() != connectivity.Shutdown {
		t.Fatalf("expected conn1 to be Shutdown, got %v", conn1.GetState())
	}
	if conn2.GetState() == connectivity.Shutdown {
		t.Fatalf("expected conn2 to remain active after selective cleanup of ms1")
	}

	globalDialerAccess.Lock()
	_, found1 := globalDialerMap[dialerConf{dest, ms1}]
	_, found2 := globalDialerMap[dialerConf{dest, ms2}]
	globalDialerAccess.Unlock()
	if found1 {
		t.Fatalf("expected ms1 entry to be removed from globalDialerMap")
	}
	if !found2 {
		t.Fatalf("expected ms2 entry to remain in globalDialerMap")
	}

	closedAll := internet.CloseStreamConnections(nil)
	if closedAll < 1 {
		t.Fatalf("expected global cleanup to close at least 1 connection, got %d", closedAll)
	}
	if conn2.GetState() != connectivity.Shutdown {
		t.Fatalf("expected conn2 to be Shutdown after global reset, got %v", conn2.GetState())
	}

	globalDialerAccess.Lock()
	remaining := len(globalDialerMap)
	globalDialerAccess.Unlock()
	if remaining != 0 {
		t.Fatalf("expected globalDialerMap to be empty after global reset, got %d entries", remaining)
	}

	conn2New, err := getGrpcClient(context.Background(), dest, ms2)
	if err != nil {
		t.Fatalf("getGrpcClient(ms2) after reset error: %v", err)
	}
	if conn2New == conn2 {
		t.Fatalf("expected a fresh ClientConn after global reset")
	}
	if conn2New.GetState() == connectivity.Shutdown {
		t.Fatalf("expected fresh ClientConn not to be Shutdown")
	}
}

func TestQingzhouGRPCGetClientWakesTransientFailureImmediately(t *testing.T) {
	defer internet.CloseStreamConnections(nil)

	// Reserve a loopback port and close it immediately so initial connect enters TransientFailure.
	probeLis, err := stdnet.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen probe port: %v", err)
	}
	port := probeLis.Addr().(*stdnet.TCPAddr).Port
	_ = probeLis.Close()

	dest := net.TCPDestination(net.LocalHostIP, net.Port(port))
	ms := &internet.MemoryStreamConfig{
		ProtocolName:     protocolName,
		ProtocolSettings: &Config{ServiceName: "svc-recover"},
	}

	conn, err := getGrpcClient(context.Background(), dest, ms)
	if err != nil {
		t.Fatalf("getGrpcClient initial error: %v", err)
	}

	waitCtx, waitCancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer waitCancel()
	for conn.GetState() != connectivity.TransientFailure {
		if !conn.WaitForStateChange(waitCtx, conn.GetState()) {
			t.Fatalf("timed out waiting for TransientFailure, state=%v", conn.GetState())
		}
	}

	// Bring a real gRPC server up on the same port while ClientConn is in backoff.
	lis, err := stdnet.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		t.Fatalf("re-listen port %d: %v", port, err)
	}
	srv := grpc.NewServer()
	go func() { _ = srv.Serve(lis) }()
	defer srv.Stop()

	// Next dial must reset backoff and reach Ready quickly instead of sleeping in exponential backoff.
	connAgain, err := getGrpcClient(context.Background(), dest, ms)
	if err != nil {
		t.Fatalf("getGrpcClient recovery error: %v", err)
	}
	if connAgain != conn {
		t.Fatalf("expected cached ClientConn to be reused and woken")
	}

	readyCtx, readyCancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer readyCancel()
	for conn.GetState() != connectivity.Ready {
		if !conn.WaitForStateChange(readyCtx, conn.GetState()) {
			t.Fatalf("timed out waiting for Ready after backoff reset, state=%v", conn.GetState())
		}
	}
}
