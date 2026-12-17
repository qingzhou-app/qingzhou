package internet

import "sync"

// StreamCleaner closes cached pooled transport connections matching ms,
// or all cached pooled transport connections when ms == nil.
type StreamCleaner func(ms *MemoryStreamConfig) int

var (
	streamCleanersMu sync.RWMutex
	streamCleaners   []StreamCleaner
)

// RegisterStreamCleaner registers a transport-level cleanup callback invoked
// when an outbound handler closes or when pooled transport connections are reset.
func RegisterStreamCleaner(cleaner StreamCleaner) {
	if cleaner == nil {
		return
	}
	streamCleanersMu.Lock()
	streamCleaners = append(streamCleaners, cleaner)
	streamCleanersMu.Unlock()
}

// CloseStreamConnections evicts and closes pooled transport connections
// belonging to ms (when ms != nil), or all pooled transport connections
// across all registered transports (when ms == nil).
func CloseStreamConnections(ms *MemoryStreamConfig) int {
	streamCleanersMu.RLock()
	cleaners := append([]StreamCleaner(nil), streamCleaners...)
	streamCleanersMu.RUnlock()

	total := 0
	for _, cleaner := range cleaners {
		total += cleaner(ms)
	}
	return total
}
