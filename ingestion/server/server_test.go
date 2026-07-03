package server

import (
	"context"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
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

// captureHandler records every slog.Record's message and attrs, so tests
// can assert on the canonical envelope (event name + slice-dimension keys)
// without parsing JSON off stdout.
type captureHandler struct {
	mu      sync.Mutex
	records []map[string]any
}

func (h *captureHandler) Enabled(context.Context, slog.Level) bool { return true }

func (h *captureHandler) Handle(_ context.Context, r slog.Record) error {
	attrs := map[string]any{"msg": r.Message}
	r.Attrs(func(a slog.Attr) bool {
		attrs[a.Key] = a.Value.Any()
		return true
	})
	h.mu.Lock()
	h.records = append(h.records, attrs)
	h.mu.Unlock()
	return nil
}

func (h *captureHandler) WithAttrs(attrs []slog.Attr) slog.Handler {
	extra := make(map[string]any, len(attrs))
	for _, a := range attrs {
		extra[a.Key] = a.Value.Any()
	}
	return &withAttrsHandler{base: h, extra: extra}
}

func (h *captureHandler) WithGroup(string) slog.Handler { return h }

// withAttrsHandler merges .With(...) attrs into every record, matching how
// main.go attaches service/env once and reuses the logger.
type withAttrsHandler struct {
	base  *captureHandler
	extra map[string]any
}

func (h *withAttrsHandler) Enabled(context.Context, slog.Level) bool { return true }

func (h *withAttrsHandler) Handle(ctx context.Context, r slog.Record) error {
	attrs := map[string]any{"msg": r.Message}
	for k, v := range h.extra {
		attrs[k] = v
	}
	r.Attrs(func(a slog.Attr) bool {
		attrs[a.Key] = a.Value.Any()
		return true
	})
	h.base.mu.Lock()
	h.base.records = append(h.base.records, attrs)
	h.base.mu.Unlock()
	return nil
}

func (h *withAttrsHandler) WithAttrs(attrs []slog.Attr) slog.Handler {
	merged := make(map[string]any, len(h.extra)+len(attrs))
	for k, v := range h.extra {
		merged[k] = v
	}
	for _, a := range attrs {
		merged[a.Key] = a.Value.Any()
	}
	return &withAttrsHandler{base: h.base, extra: merged}
}

func (h *withAttrsHandler) WithGroup(string) slog.Handler { return h }

func (h *captureHandler) find(msg string) map[string]any {
	h.mu.Lock()
	defer h.mu.Unlock()
	for _, r := range h.records {
		if r["msg"] == msg {
			return r
		}
	}
	return nil
}

func newTestServer(t *testing.T, pub *capturePublisher, burst, logSampleN int) (http.Handler, *captureHandler) {
	t.Helper()
	l := ratelimit.New(1, burst, time.Minute)
	t.Cleanup(l.Close)
	cap := &captureHandler{}
	logger := slog.New(cap).With("service", "ingestion-api", "env", "test")
	return New(l, pub, logger, logSampleN).Handler(), cap
}

func post(h http.Handler, body string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodPost, "/v1/ingest", strings.NewReader(body))
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	return w
}

func TestIngestAccepted(t *testing.T) {
	pub := &capturePublisher{}
	h, _ := newTestServer(t, pub, 10, 1)

	w := post(h, `{"tenant_id":"acme","prompt":"hi","response":"hello"}`)
	if w.Code != http.StatusAccepted {
		t.Fatalf("want 202, got %d: %s", w.Code, w.Body)
	}
	if len(pub.tenants) != 1 || pub.tenants[0] != "acme" {
		t.Fatalf("expected publish for acme, got %v", pub.tenants)
	}
}

func TestValidation(t *testing.T) {
	h, _ := newTestServer(t, &capturePublisher{}, 10, 1)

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
	h, cap := newTestServer(t, &capturePublisher{}, 1, 1)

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

	rec := cap.find("tenant_throttled")
	if rec == nil {
		t.Fatal("expected a tenant_throttled event")
	}
	if rec["tenant_id"] != "a" || rec["failure_mode"] != "rate_limited" {
		t.Fatalf("throttle event missing slice keys: %+v", rec)
	}
	if rec["service"] != "ingestion-api" || rec["env"] != "test" {
		t.Fatalf("throttle event missing base envelope attrs: %+v", rec)
	}
}

func TestQueueFailureReturns502(t *testing.T) {
	h, cap := newTestServer(t, &capturePublisher{fail: true}, 10, 1)
	if w := post(h, `{"tenant_id":"a","prompt":"x"}`); w.Code != http.StatusBadGateway {
		t.Fatalf("want 502, got %d", w.Code)
	}
	rec := cap.find("publish_failed")
	if rec == nil || rec["failure_mode"] != "publish_error" {
		t.Fatalf("expected publish_failed event with failure_mode, got %+v", rec)
	}
}

func TestRecordIngestedCarriesSliceDimensions(t *testing.T) {
	h, cap := newTestServer(t, &capturePublisher{}, 10, 1) // sample every request

	body := `{"tenant_id":"acme","prompt":"hola","response":"hi","lang":"ES","model":"claude-sonnet-5",
	          "client":{"platform":"AAOS","os_version":"12"}}`
	if w := post(h, body); w.Code != http.StatusAccepted {
		t.Fatalf("want 202, got %d: %s", w.Code, w.Body)
	}

	rec := cap.find("record_ingested")
	if rec == nil {
		t.Fatal("expected a record_ingested event")
	}
	// normalize(): lang trimmed (not case-folded — BCP-47 case is
	// meaningful for region subtags), client platform lowercased.
	if rec["lang"] != "ES" {
		t.Errorf("lang: want ES (untouched case), got %v", rec["lang"])
	}
	if rec["serving_model"] != "claude-sonnet-5" {
		t.Errorf("serving_model: got %v", rec["serving_model"])
	}
	if rec["client_platform"] != "aaos" {
		t.Errorf("client_platform: want normalized 'aaos', got %v", rec["client_platform"])
	}
	if rec["client_os_version"] != "12" {
		t.Errorf("client_os_version: got %v", rec["client_os_version"])
	}
}

func TestRecordIngestedSampling(t *testing.T) {
	h, cap := newTestServer(t, &capturePublisher{}, 100, 5) // 1-in-5

	for i := 0; i < 12; i++ {
		post(h, `{"tenant_id":"acme","prompt":"x"}`)
	}

	cap.mu.Lock()
	n := 0
	for _, r := range cap.records {
		if r["msg"] == "record_ingested" {
			n++
		}
	}
	cap.mu.Unlock()

	if n != 2 { // 12/5 = 2 complete cycles
		t.Fatalf("want 2 sampled record_ingested events out of 12, got %d", n)
	}
}
