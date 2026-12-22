package proc

import (
	"net/netip"
	"sync"
	"sync/atomic"
)

// Origin is the program behind one connection, once it is known.
type Origin struct {
	app  atomic.Pointer[App]
	done chan struct{}
}

// App returns nil while the search runs and if nothing was found.
func (o *Origin) App() *App { return o.app.Load() }

// Done is closed when the search is over.
func (o *Origin) Done() <-chan struct{} { return o.done }

type job struct {
	pair pair
	o    *Origin
}

// Finder looks programs up in the background. Connections that arrive
// together share one look at the system's table.
type Finder struct {
	mu     sync.Mutex
	queue  []job
	active bool
	names  map[int]*App // of the processes seen in the last round
}

// Find starts a search for the program that connected from client to server.
// It returns at once.
func (f *Finder) Find(client, server netip.AddrPort) *Origin {
	o := &Origin{done: make(chan struct{})}
	// Another machine's programs cannot be seen.
	if !supported || !(client.Addr().Unmap().IsLoopback() || client.Addr().Unmap() == server.Addr().Unmap()) {
		close(o.done)
		return o
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	f.queue = append(f.queue, job{pair{client.Port(), server.Port()}, o})
	if !f.active {
		f.active = true
		go f.run()
	}
	return o
}

func (f *Finder) run() {
	for {
		f.mu.Lock()
		jobs := f.queue
		f.queue = nil
		if len(jobs) == 0 {
			f.active = false
			f.mu.Unlock()
			return
		}
		f.mu.Unlock()
		// Read after the connections were made, so they are in it.
		owners := owners()
		seen := make(map[int]*App, len(f.names))
		for _, j := range jobs {
			if pid := owners[j.pair]; pid > 0 {
				a := seen[pid]
				if a == nil {
					// A process ID may be reused, so the name is asked for again
					// in every round; equal answers share their memory.
					if exe := executable(pid); exe != "" {
						name, dir := bundle(exe)
						if a = f.names[pid]; a == nil || a.Path != dir {
							a = &App{PID: pid, Name: name, Path: dir}
						}
						seen[pid] = a
					}
				}
				j.o.app.Store(a)
			}
			close(j.o.done)
		}
		f.names = seen
	}
}
