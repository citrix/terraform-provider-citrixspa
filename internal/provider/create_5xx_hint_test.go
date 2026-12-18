package provider

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/hashicorp/terraform-plugin-framework/resource"
)

// fakeAppBackend mimics the service's create path: the application is written
// first, then a follow-up step (the customer-record update or the SSO edge)
// fails and the request is answered with failStatus — the application stays.
// Like the service, a later create with the same name is refused with 409.
type fakeAppBackend struct {
	mu         sync.Mutex
	failStatus int
	names      map[string]bool
	posts      int
}

func (f *fakeAppBackend) client() *APIClient {
	c := NewAPIClient("https://test.example.com", "cust-123", "tok-abc", nil, 0, false, false, nil, "test-agent")
	c.HTTPClient.Transport = roundTripFunc(func(req *http.Request) (*http.Response, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		status, body := http.StatusNotFound, `{}`
		if req.Method == http.MethodPost && strings.HasSuffix(req.URL.Path, "/applications") {
			f.posts++
			var app Application
			raw, _ := io.ReadAll(req.Body)
			_ = json.Unmarshal(raw, &app)
			switch {
			case f.names[app.Name]:
				status, body = http.StatusConflict, `{"type":"https://errors-api.cloud.com/common/dependenciesConflict","detail":"An application with this name already exists for the customer."}`
			default:
				f.names[app.Name] = true // written before the failing follow-up step
				status, body = f.failStatus, fmt.Sprintf(`{"detail":"Error while creating application for customer","parameters":[{"name":"error","value":%d}]}`, f.failStatus)
			}
		}
		return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header), Request: req}, nil
	})
	return c
}

// A create that the service answers with any 5xx may already have written the
// application. Nothing is adopted, but the error must say so and point at
// terraform import — otherwise the user sees a bare error and every re-apply
// fails with 409 on the duplicate name.
func TestCreate5xxAfterWriteShowsImportHint(t *testing.T) {
	for _, status := range []int{http.StatusInternalServerError, http.StatusBadGateway, http.StatusServiceUnavailable, http.StatusGatewayTimeout} {
		t.Run(fmt.Sprint(status), func(t *testing.T) {
			be := &fakeAppBackend{failStatus: status, names: map[string]bool{}}
			c := be.client()

			first := runApplicationCreate(t, c)
			if !first.Diagnostics.HasError() {
				t.Fatal("a failed create must surface an error")
			}
			if id := stateID(t, first); id != "" {
				t.Fatalf("nothing may be adopted after a %d, got %q", status, id)
			}
			if d := first.Diagnostics.Errors()[0].Detail(); !strings.Contains(d, "terraform import") {
				t.Errorf("HTTP %d: the application was written, but the error has no import hint:\n%s", status, d)
			}

			// The retry the user would do next: refused as a duplicate.
			second := runApplicationCreate(t, c)
			if d := second.Diagnostics.Errors()[0].Detail(); !strings.Contains(d, "409") {
				t.Errorf("re-apply after a written-then-%d create should hit 409, got:\n%s", status, d)
			}
			if be.posts != 2 {
				t.Errorf("expected exactly 2 POSTs (no automatic retry of a create), got %d", be.posts)
			}
		})
	}
}

// stateID returns the ID Create wrote to state, or "" when nothing was saved.
func stateID(t *testing.T, resp *resource.CreateResponse) string {
	t.Helper()
	if resp.State.Raw.IsNull() {
		return ""
	}
	var m ApplicationResourceModel
	if d := resp.State.Get(context.Background(), &m); d.HasError() {
		return ""
	}
	return m.ID.ValueString()
}

func TestRequestMayHaveTakenEffect(t *testing.T) {
	transport := func(inner error) error {
		return fmt.Errorf("failed to make request (transaction ID: x): %w", &url.Error{Op: "Post", URL: "https://x/applications", Err: inner})
	}
	sent := func(inner error) error { return &RequestSentError{Err: transport(inner)} }
	cases := []struct {
		name string
		err  error
		want bool
	}{
		{"500", &APIError{StatusCode: 500}, true},
		{"502", &APIError{StatusCode: 502}, true},
		{"503", &APIError{StatusCode: 503}, true},
		{"504", &APIError{StatusCode: 504}, true},
		{"400", &APIError{StatusCode: 400}, false},
		{"400 whose text reads status 500", poisonedStatus500Error(), false},
		{"404", &APIError{StatusCode: 404}, false},
		{"409", &APIError{StatusCode: 409}, false},
		{"429", &APIError{StatusCode: 429}, false},
		{"timeout after the request was written", sent(context.DeadlineExceeded), true},
		{"EOF after the request was written", sent(io.EOF), true},
		{"body read failed after a response", &RequestSentError{Err: fmt.Errorf("failed to read response body: %w", io.ErrUnexpectedEOF)}, true},
		// A transport error alone is not evidence of delivery: only RequestSentError is.
		{"transport EOF, request not written", transport(io.EOF), false},
		{"transport timeout, request not written", transport(context.DeadlineExceeded), false},
		{"token request transport failure", fmt.Errorf("failed to get auth token: %w", transport(io.EOF)), false},
		{"marshal failure", fmt.Errorf("failed to marshal request body: %w", errors.New("bad")), false},
		{"rate limiter wait cancelled", fmt.Errorf("rate limit exceeded (transaction ID: x): %w", context.Canceled), false},
		{"nil", nil, false},
	}
	for _, tc := range cases {
		if got := RequestMayHaveTakenEffect(tc.err); got != tc.want {
			t.Errorf("%s: RequestMayHaveTakenEffect = %v, want %v", tc.name, got, tc.want)
		}
	}
}

// The classification above, checked against real failures from the real
// client on localhost rather than hand-built errors. posts counts application
// requests that reached the handler.
func TestRequestMayHaveTakenEffectRealTransport(t *testing.T) {
	newClient := func(base string, tp TokenProvider) *APIClient {
		token := "tok-abc"
		if tp != nil {
			token = ""
		}
		c := NewAPIClient(base, "cust-123", token, nil, 0, false, false, tp, "test-agent")
		c.HTTPClient.Timeout = 300 * time.Millisecond
		return c
	}
	create := func(c *APIClient) error {
		_, err := c.CreateApplication(context.Background(), &Application{Name: "n", Type: "web"})
		return err
	}
	check := func(t *testing.T, err error, want bool) {
		t.Helper()
		if err == nil {
			t.Fatal("expected the create to fail")
		}
		if got := RequestMayHaveTakenEffect(err); got != want {
			t.Errorf("RequestMayHaveTakenEffect = %v, want %v for: %v", got, want, err)
		}
	}

	// Sent: the server got the request, the outcome is unknown.
	t.Run("connection dropped after the request was read", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			_, _ = io.ReadAll(r.Body)
			conn, _, _ := w.(http.Hijacker).Hijack()
			conn.Close()
		}))
		defer srv.Close()
		check(t, create(newClient(srv.URL, nil)), true)
	})
	t.Run("timeout waiting for the response", func(t *testing.T) {
		release := make(chan struct{})
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { <-release }))
		defer srv.Close()
		defer close(release)
		check(t, create(newClient(srv.URL, nil)), true)
	})
	t.Run("201 with a truncated body", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Length", "100")
			w.WriteHeader(http.StatusCreated)
			_, _ = w.Write([]byte(`{"id":"x"`))
			conn, _, _ := w.(http.Hijacker).Hijack()
			conn.Close()
		}))
		defer srv.Close()
		check(t, create(newClient(srv.URL, nil)), true)
	})
	t.Run("201 with an unparseable body", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.WriteHeader(http.StatusCreated)
			_, _ = w.Write([]byte(`<html>oops</html>`))
		}))
		defer srv.Close()
		check(t, create(newClient(srv.URL, nil)), true)
	})

	// The status line arrived, so the server's answer is known even though the
	// body was cut off: a rejected create must not suggest an import.
	t.Run("409 with a truncated body", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Length", "100")
			w.WriteHeader(http.StatusConflict)
			_, _ = w.Write([]byte(`{"detail":"exists`))
			conn, _, _ := w.(http.Hijacker).Hijack()
			conn.Close()
		}))
		defer srv.Close()
		err := create(newClient(srv.URL, nil))
		check(t, err, false)
		var apiErr *APIError
		if !errors.As(err, &apiErr) || apiErr.StatusCode != http.StatusConflict {
			t.Errorf("want the 409 kept as an APIError, got: %v", err)
		}
	})

	// Never sent: the application request did not reach the server.
	t.Run("connection refused", func(t *testing.T) {
		srv := httptest.NewServer(http.NotFoundHandler())
		base := srv.URL
		srv.Close() // nothing listens on this port any more
		check(t, create(newClient(base, nil)), false)
	})
	t.Run("token request fails in transport", func(t *testing.T) {
		orig := tokenRetryBaseDelay
		tokenRetryBaseDelay = time.Millisecond
		defer func() { tokenRetryBaseDelay = orig }()
		tok := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			conn, _, _ := w.(http.Hijacker).Hijack()
			conn.Close()
		}))
		defer tok.Close()
		var posts int32
		app := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { atomic.AddInt32(&posts, 1) }))
		defer app.Close()
		check(t, create(newClient(app.URL, NewAuthenticatedClient(tok.URL, "cust-123", "id", "secret", false))), false)
		if posts != 0 {
			t.Errorf("no application request should have been sent, got %d", posts)
		}
	})
	t.Run("TLS handshake alert", func(t *testing.T) {
		var posts int32
		srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { atomic.AddInt32(&posts, 1) }))
		srv.TLS = &tls.Config{MinVersion: tls.VersionTLS13}
		srv.StartTLS()
		defer srv.Close()
		c := newClient(srv.URL, nil)
		c.HTTPClient.Transport = &http.Transport{TLSClientConfig: &tls.Config{InsecureSkipVerify: true, MaxVersion: tls.VersionTLS12}} //nolint:gosec // test-only: forces a protocol-version alert
		check(t, create(c), false)
	})
	t.Run("TLS handshake timeout", func(t *testing.T) {
		ln, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		defer ln.Close()
		go func() {
			for {
				conn, err := ln.Accept()
				if err != nil {
					return
				}
				go func() { time.Sleep(2 * time.Second); conn.Close() }() // never answers the handshake
			}
		}()
		c := newClient("https://"+ln.Addr().String(), nil)
		c.HTTPClient.Transport = &http.Transport{TLSHandshakeTimeout: 200 * time.Millisecond}
		check(t, create(c), false)
	})
	t.Run("reused connection fails before writing, redial refused", func(t *testing.T) {
		// The transport retries a reused connection that failed with nothing
		// written; that retry's dial fails. The first attempt's WroteRequest
		// must not make this look sent.
		var posts int32
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Method == http.MethodPost {
				atomic.AddInt32(&posts, 1)
			}
			_, _ = w.Write([]byte(`{}`))
		}))
		defer srv.Close()
		var broken atomic.Bool
		d := &net.Dialer{}
		c := newClient(srv.URL, nil)
		c.HTTPClient.Transport = &http.Transport{DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			if broken.Load() {
				return nil, errors.New("dial tcp: connection refused")
			}
			conn, err := d.DialContext(ctx, network, addr)
			if err != nil {
				return nil, err
			}
			return brokenWriteConn{Conn: conn, broken: &broken}, nil
		}}
		if _, err := c.GetApplication(context.Background(), "warm-up"); err != nil {
			t.Fatal(err)
		}
		broken.Store(true)
		check(t, create(c), false)
		if posts != 0 {
			t.Errorf("no application request should have been sent, got %d", posts)
		}
	})
}

// brokenWriteConn fails every write with nothing written once broken is set,
// like a keep-alive connection the peer has already reset.
type brokenWriteConn struct {
	net.Conn
	broken *atomic.Bool
}

func (c brokenWriteConn) Write(b []byte) (int, error) {
	if c.broken.Load() {
		return 0, errors.New("write: broken pipe")
	}
	return c.Conn.Write(b)
}
