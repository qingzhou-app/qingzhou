package grpc

import (
	"github.com/xtls/xray-core/transport/internet"
	"google.golang.org/grpc"
)

func init() {
	internet.RegisterStreamCleaner(purgeGRPCConnections)
}

func purgeGRPCConnections(ms *internet.MemoryStreamConfig) int {
	globalDialerAccess.Lock()
	if len(globalDialerMap) == 0 {
		globalDialerAccess.Unlock()
		return 0
	}
	var toClose []*grpc.ClientConn
	for key, conn := range globalDialerMap {
		if ms == nil || key.MemoryStreamConfig == ms {
			delete(globalDialerMap, key)
			if conn != nil {
				toClose = append(toClose, conn)
			}
		}
	}
	globalDialerAccess.Unlock()

	for _, conn := range toClose {
		_ = conn.Close()
	}
	return len(toClose)
}
