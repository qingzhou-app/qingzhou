package splithttp

import (
	"github.com/xtls/xray-core/common"
	"github.com/xtls/xray-core/transport/internet"
)

func init() {
	internet.RegisterStreamCleaner(purgeSplitHTTPConnections)
}

func purgeSplitHTTPConnections(ms *internet.MemoryStreamConfig) int {
	globalDialerAccess.Lock()
	if len(globalDialerMap) == 0 {
		globalDialerAccess.Unlock()
		return 0
	}
	var clients []*XmuxClient
	evicted := 0
	for key, mgr := range globalDialerMap {
		if ms == nil ||
			key.MemoryStreamConfig == ms ||
			(ms.DownloadSettings != nil && key.MemoryStreamConfig == ms.DownloadSettings) {
			delete(globalDialerMap, key)
			evicted++
			if mgr != nil {
				for _, xc := range mgr.xmuxClients {
					if xc != nil {
						xc.NotUsed.Store(true)
						clients = append(clients, xc)
					}
				}
				mgr.xmuxClients = nil
			}
		}
	}
	globalDialerAccess.Unlock()

	for _, xc := range clients {
		if xc.XmuxConn == nil {
			continue
		}
		if dc, ok := xc.XmuxConn.(*DefaultDialerClient); ok {
			if dc.client != nil {
				dc.client.CloseIdleConnections()
			}
			if dc.uploadRawPool != nil {
				for i := 0; i < 64; i++ {
					raw := dc.uploadRawPool.Get()
					if raw == nil {
						break
					}
					_ = common.Close(raw)
				}
			}
		}
		_ = common.Close(xc.XmuxConn)
	}
	return evicted
}
