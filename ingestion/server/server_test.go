package server

import (
	"context"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/odyrsohn/mlops/multi-tenant-ingestion/ingestion/ratelimit"
)

type capturePublisher struct {
	tenants []string
	fail    bool
}

func (c *capturePublisher) Publish(_ context.Context, tenantID string, _ []byte) error {
	if c.fail {
		return context.DeadlineExceeded
	}
	c.tenants = append(c.tenants, tenantID)
	return nil
}

func newTestServer(t *testing.T, pub *capturePublisher, burst int) http.Handler {
	t.Helper()
	l := ratelimit.New(1, burst, time.Minute)
	t.Cleanup(l.Close)
	return New(l, pub, slog.Default()).Handler()
}

func post(h http.Handler, body string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodPost, "/v1/ingest", strings.NewReader(body))
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	return w
}

func TestIngestAccepted(t *testing.T) {
	pub := &capturePublisher{}
	h := newTestServer(t, pub, 10)

	w := post(h, `{"tenant_id":"acme","prompt":"hi","response":"hello"}`)
	if w.Code != http.StatusAccepted {
		t.Fatalf("want 202, got %d: %s", w.Code, w.Body)
	}
	if len(pub.tenants) != 1 || pub.tenants[0] != "acme" {
		t.Fatalf("expected publish for acme, got %v", pub.tenants)
	}
}

func TestValidation(t *testing.T) {
	h := newTestServer(t, &capturePublisher{}, 10)

	cases := map[string]struct {
		body string
		code int
	}{
		"malformed json":    {"{", http.StatusBadRequest},
		"missing tenant":    {`{"prompt":"x"}`, http.StatusUnprocessableEntity},
		"empty prompt+resp": {`{"tenant_id":"a"}`, http.StatusUnprocessableEntity},
	}
	for name, tc := range cases {
		if w := post(h, tc.body); w.Code != tc.code {
			t.Errorf("%s: want %d, got %d", name, tc.code, w.Code)
		}
	}
}

func TestRateLimitReturns429(t *testing.T) {
	h := newTestServer(t, &capturePublisher{}, 1)

	if w := post(h, `{"tenant_id":"a","prompt":"x"}`); w.Code != http.StatusAccepted {
		t.Fatalf("first request should pass, got %d", w.Code)
	}
	w := post(h, `{"tenant_id":"a","prompt":"x"}`)
	if w.Code != http.StatusTooManyRequests {
		t.Fatalf("want 429, got %d", w.Code)
	}
	if w.Header().Get("Retry-After") == "" {
		t.Fatal("429 must carry Retry-After")
	}
}

func TestQueueFailureReturns502(t *testing.T) {
	h := newTestServer(t, &capturePublisher{fail: true}, 10)
	if w := post(h, `{"tenant_id":"a","prompt":"x"}`); w.Code != http.StatusBadGateway {
		t.Fatalf("want 502, got %d", w.Code)
	}
}
