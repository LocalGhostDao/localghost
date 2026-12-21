package egress

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestAKeyGoesToOneHostAndFollowsNothing(t *testing.T) {
	leaked := false
	other := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { leaked = true }))
	defer other.Close()
	var auth, method, body string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/away" {
			http.Redirect(w, r, other.URL, http.StatusFound)
			return
		}
		b, _ := io.ReadAll(r.Body)
		auth, method, body = r.Header.Get("Authorization"), r.Method, string(b)
		w.Write([]byte(`{}`))
	}))
	defer srv.Close()
	c := NewUnguarded()
	if f, err := c.GetKeyed(context.Background(), "a", srv.URL+"/x", "agt_k"); err != nil || f.Status != 200 || auth != "Bearer agt_k" || method != "GET" {
		t.Fatalf("%+v %v %q", f, err, auth)
	}
	if f, _ := c.GetKeyed(context.Background(), "a", srv.URL+"/away", "agt_k"); f.Status != 302 || leaked {
		t.Fatalf("a redirect was followed with a key: %+v leaked=%v", f, leaked)
	}
	if f, _ := c.GetKeyed(context.Background(), "a", srv.URL+"/x", ""); f.Status != 200 || auth != "" {
		t.Fatalf("no key: %q", auth)
	}
	if f, _ := c.PostJSON(context.Background(), "a", srv.URL+"/x", []byte(`{"a":1}`)); f.Status != 200 || method != "POST" || body != `{"a":1}` {
		t.Fatalf("%+v %s %s", f, method, body)
	}
	// the destination rule holds here as everywhere
	if f, _ := New().GetKeyed(context.Background(), "a", srv.URL+"/x", "agt_k"); f.Status != 0 || f.Error == "" {
		t.Fatalf("loopback over plain http: %+v", f)
	}
}
