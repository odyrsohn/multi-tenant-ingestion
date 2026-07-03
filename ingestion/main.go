// Command ingestion runs the multi-tenant LLM traffic ingestion API.
package main

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"syscall"
	"time"

	"github.com/odyrsohn/mlops/multi-tenant-ingestion/ingestion/queue"
	"github.com/odyrsohn/mlops/multi-tenant-ingestion/ingestion/ratelimit"
	"github.com/odyrsohn/mlops/multi-tenant-ingestion/ingestion/server"
)

func main() {
	// Canonical envelope base attrs: every log line from this service
	// carries "service" and "env" so on-call can slice across services in
	// CloudWatch Logs Insights (see docs/sdd + .plan/standardized-logging.md).
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil)).With(
		"service", "ingestion-api",
		"env", envOr("APP_ENV", "dev"),
	)

	addr := envOr("LISTEN_ADDR", ":8080")
	rate := envFloatOr("TENANT_RATE_PER_SEC", 50)
	burst := envIntOr("TENANT_BURST", 100)
	logSampleN := envIntOr("INGEST_LOG_SAMPLE", server.IngestLogSampleDefault)

	limiter := ratelimit.New(rate, burst, 10*time.Minute)
	defer limiter.Close()

	var pub queue.Publisher
	if queueURL := os.Getenv("SQS_QUEUE_URL"); queueURL != "" {
		p, err := queue.NewSQSPublisher(context.Background(), queueURL)
		if err != nil {
			logger.Error("sqs_init_failed", "err", err)
			os.Exit(1)
		}
		pub = p
		logger.Info("publishing_to_sqs", "queue_url", queueURL)
	} else {
		pub = &queue.LogPublisher{Logger: logger}
		logger.Warn("local_log_sink_mode", "reason", "SQS_QUEUE_URL not set")
	}

	srv := &http.Server{
		Addr:              addr,
		Handler:           server.New(limiter, pub, logger, logSampleN).Handler(),
		ReadHeaderTimeout: 5 * time.Second,
	}

	go func() {
		logger.Info("server_started", "addr", addr, "rate", rate, "burst", burst, "log_sample_n", logSampleN)
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			logger.Error("server_failed", "err", err)
			os.Exit(1)
		}
	}()

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)
	<-stop

	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	_ = srv.Shutdown(ctx)
	logger.Info("shutdown_complete")
}

func envOr(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func envIntOr(key string, def int) int {
	if v := os.Getenv(key); v != "" {
		if n, err := strconv.Atoi(v); err == nil {
			return n
		}
	}
	return def
}

func envFloatOr(key string, def float64) float64 {
	if v := os.Getenv(key); v != "" {
		if f, err := strconv.ParseFloat(v, 64); err == nil {
			return f
		}
	}
	return def
}
