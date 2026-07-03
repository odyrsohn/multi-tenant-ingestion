// Package server exposes the ingestion HTTP API.
package server

import (
	"encoding/json"
	"log/slog"
	"net/http"
	"time"

	"github.com/odyrsohn/mlops/multi-tenant-ingestion/ingestion/queue"
	"github.com/odyrsohn/mlops/multi-tenant-ingestion/ingestion/ratelimit"
)

const maxBodyBytes = 1 << 20 // 1 MiB per record

// Record is one unit of production LLM traffic.
type Record struct {
	TenantID   string            `json:"tenant_id"`
	Prompt     string            `json:"prompt"`
	Response   string            `json:"response"`
	Model      string            `json:"model,omitempty"`
	Metadata   map[string]string `json:"metadata,omitempty"`
	ReceivedAt time.Time         `json:"received_at,omitempty"`
}

type Server struct {
	limiter *ratelimit.Limiter
	pub     queue.Publisher
	logger  *slog.Logger
}

func New(limiter *ratelimit.Limiter, pub queue.Publisher, logger *slog.Logger) *Server {
	return &Server{limiter: limiter, pub: pub, logger: logger}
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

	if !s.limiter.Allow(rec.TenantID) {
		// Structured throttle event: a CloudWatch metric filter counts these
		// into the ThrottledRequests metric (iac/observability.tf).
		s.logger.Warn("tenant throttled", "tenant_id", rec.TenantID)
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
		s.logger.Error("publish failed", "tenant_id", rec.TenantID, "err", err)
		writeErr(w, http.StatusBadGateway, "queue unavailable")
		return
	}

	w.WriteHeader(http.StatusAccepted)
	_ = json.NewEncoder(w).Encode(map[string]string{"status": "queued"})
}

func writeErr(w http.ResponseWriter, code int, msg string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(map[string]string{"error": msg})
}
