// Package server exposes the ingestion HTTP API.
package server

import (
	"encoding/json"
	"log/slog"
	"net/http"
	"strings"
	"sync/atomic"
	"time"

	"github.com/odyrsohn/mlops/multi-tenant-ingestion/ingestion/queue"
	"github.com/odyrsohn/mlops/multi-tenant-ingestion/ingestion/ratelimit"
)

const maxBodyBytes = 1 << 20 // 1 MiB per record

// IngestLogSampleDefault: emit 1-in-N record_ingested events by default.
// Every record still reaches the queue; only the observability event is
// sampled, since it fires on the hot path.
const IngestLogSampleDefault = 100

// Client identifies the runtime/platform that produced the traffic —
// slice dimension 4 (e.g. AAOS 12, ChromeOS). Values are normalized
// (lowercased platform) on ingest; both fields are optional.
type Client struct {
	Platform   string `json:"platform,omitempty"`   // e.g. "aaos", "chromeos", "ios", "android"
	OSVersion  string `json:"os_version,omitempty"` // e.g. "12", "120.0.6099.234"
	AppVersion string `json:"app_version,omitempty"`
}

// Record is one unit of production LLM traffic.
type Record struct {
	TenantID   string            `json:"tenant_id"`
	Prompt     string            `json:"prompt"`
	Response   string            `json:"response"`
	Model      string            `json:"model,omitempty"` // serving model — slice dimension 5
	Lang       string            `json:"lang,omitempty"`  // BCP-47, e.g. "es", "en-US" — slice dimension 3
	Client     *Client           `json:"client,omitempty"`
	Metadata   map[string]string `json:"metadata,omitempty"`
	ReceivedAt time.Time         `json:"received_at,omitempty"`
}

// normalize trims and lowercases fields used for slicing, so "AAOS"/"aaos"
// and "Es"/"es" collapse to one value in logs, alerts and the results lake.
func (r *Record) normalize() {
	r.Lang = strings.TrimSpace(r.Lang)
	if r.Client != nil {
		r.Client.Platform = strings.ToLower(strings.TrimSpace(r.Client.Platform))
		r.Client.OSVersion = strings.TrimSpace(r.Client.OSVersion)
		r.Client.AppVersion = strings.TrimSpace(r.Client.AppVersion)
	}
}

type Server struct {
	limiter    *ratelimit.Limiter
	pub        queue.Publisher
	logger     *slog.Logger
	logSampleN int
	ingestSeq  atomic.Uint64
}

// New builds a Server. logSampleN controls how often the (verbose,
// hot-path) record_ingested event is emitted: 1 in logSampleN requests.
// 0 or 1 disables sampling (log every request); pass
// IngestLogSampleDefault for the standard rate.
func New(limiter *ratelimit.Limiter, pub queue.Publisher, logger *slog.Logger, logSampleN int) *Server {
	if logSampleN < 1 {
		logSampleN = 1
	}
	return &Server{limiter: limiter, pub: pub, logger: logger, logSampleN: logSampleN}
}

func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /v1/ingest", s.handleIngest)
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
	})
	return mux
}

func (s *Server) handleIngest(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)

	var rec Record
	if err := json.NewDecoder(r.Body).Decode(&rec); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid JSON payload")
		return
	}
	if rec.TenantID == "" {
		writeErr(w, http.StatusUnprocessableEntity, "tenant_id is required")
		return
	}
	if rec.Prompt == "" && rec.Response == "" {
		writeErr(w, http.StatusUnprocessableEntity, "prompt or response is required")
		return
	}

	rec.normalize()

	if !s.limiter.Allow(rec.TenantID) {
		// Event name + keys are a compatibility contract: a CloudWatch
		// metric filter counts these into ThrottledRequests
		// (iac/observability.tf) and the on-call "by-tenant" saved query
		// filters on tenant_id.
		s.logger.Warn("tenant_throttled", "tenant_id", rec.TenantID, "failure_mode", "rate_limited")
		w.Header().Set("Retry-After", "1")
		writeErr(w, http.StatusTooManyRequests, "tenant rate limit exceeded")
		return
	}

	rec.ReceivedAt = time.Now().UTC()
	body, err := json.Marshal(rec)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, "serialization failure")
		return
	}
	if err := s.pub.Publish(r.Context(), rec.TenantID, body); err != nil {
		s.logger.Error("publish_failed", "tenant_id", rec.TenantID, "failure_mode", "publish_error", "err", err)
		writeErr(w, http.StatusBadGateway, "queue unavailable")
		return
	}

	// Sampled: this fires on every accepted request, so only 1-in-N is
	// logged. The queue publish above is never sampled — this only affects
	// the observability event.
	if s.ingestSeq.Add(1)%uint64(s.logSampleN) == 0 {
		attrs := []any{"tenant_id", rec.TenantID}
		if rec.Lang != "" {
			attrs = append(attrs, "lang", rec.Lang)
		}
		if rec.Model != "" {
			attrs = append(attrs, "serving_model", rec.Model)
		}
		if rec.Client != nil {
			if rec.Client.Platform != "" {
				attrs = append(attrs, "client_platform", rec.Client.Platform)
			}
			if rec.Client.OSVersion != "" {
				attrs = append(attrs, "client_os_version", rec.Client.OSVersion)
			}
		}
		s.logger.Info("record_ingested", attrs...)
	}

	w.WriteHeader(http.StatusAccepted)
	_ = json.NewEncoder(w).Encode(map[string]string{"status": "queued"})
}

func writeErr(w http.ResponseWriter, code int, msg string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(map[string]string{"error": msg})
}
