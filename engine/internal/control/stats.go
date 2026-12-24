package control

import (
	"fmt"
	"net/http"
)

// stats sums up the records of a filter by what "by" names.
func (e *Engine) stats(w http.ResponseWriter, r *http.Request) {
	after, err := number(r, "after", 0)
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	f, err := filter(r, after)
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	by := r.URL.Query().Get("by")
	out, ok := e.Store.Stats(f, by)
	if !ok {
		fail(w, http.StatusBadRequest, fmt.Errorf("bad by %q", by))
		return
	}
	send(w, out)
}
