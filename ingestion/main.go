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
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))

	addr := envOr("LISTEN_ADDR", ":8080")
	rate := envFloatOr("TENANT_RATE_PER_SEC", 50)
	burst := envIntOr("TENANT_BURST", 100)

	limiter := ratelimit.New(rate, burst, 10*time.Minute)
	defer limiter.Close()

	var pub queue.Publisher
	if queueURL := os.Getenv("SQS_QUEUE_URL"); queueURL != "" {
		p, err := queue.NewSQSPublisher(context.Background(), queueURL)
		if err != nil {
			logger.Error("sqs init failed", "err", err)
			os.Exit(1)
		}
		pub = p
		logger.Info("publishing to SQS", "queue_url", queueURL)
	} else {
		pub = &queue.LogPublisher{Logger: logger}
		logger.Warn("SQS_QUEUE_URL not set; running in local log-sink mode")
	}

	srv := &http.Server{
		Addr:              addr,
		Handler:           server.New(limiter, pub, logger).Handler(),
		ReadHeaderTimeout: 5 * time.Second,
	}

	go func() {
		logger.Info("ingestion API listening", "addr", addr, "rate", rate, "burst", burst)
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			logger.Error("server failed", "err", err)
			os.Exit(1)
		}
	}()

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)
	<-stop

	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	_ = srv.Shutdown(ctx)
	logger.Info("shutdown complete")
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
