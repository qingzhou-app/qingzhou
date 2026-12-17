package hysteria

import "github.com/xtls/xray-core/transport/internet"

func init() {
	internet.RegisterStreamCleaner(purgeHysteriaConnections)
}

func ensureClientManager() {
	initmanager.Do(func() {
		manager = &clientManager{
			m: make(map[dialerConf]*client),
		}
		go manager.clean()
	})
}

func purgeHysteriaConnections(ms *internet.MemoryStreamConfig) int {
	ensureClientManager()

	manager.Lock()
	var toClose []*client
	for key, c := range manager.m {
		if ms == nil || key.MemoryStreamConfig == ms {
			delete(manager.m, key)
			if c != nil {
				toClose = append(toClose, c)
			}
		}
	}
	manager.Unlock()

	for _, c := range toClose {
		c.Lock()
		c.close()
		c.Unlock()
	}
	return len(toClose)
}
