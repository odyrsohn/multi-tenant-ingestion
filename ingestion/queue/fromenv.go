package queue

import (
	"context"
	"fmt"
	"log/slog"
	"os"
)

// FromEnv selects the queue backend from configuration — the app-layer half
// of the multi-cloud contract (see docs/cloud-portability.md):
//
//	CLOUD_PROVIDER=aws    -> SQS        (requires SQS_QUEUE_URL)
//	CLOUD_PROVIDER=azure  -> Service Bus (requires SERVICEBUS_NAMESPACE + SERVICEBUS_QUEUE)
//	unset                 -> legacy behavior: SQS if SQS_QUEUE_URL is set,
//	                         otherwise the local log sink (dev mode).
//
// Switching clouds is therefore configuration, never a code change.
func FromEnv(ctx context.Context, logger *slog.Logger) (Publisher, error) {
	provider := os.Getenv("CLOUD_PROVIDER")

	switch provider {
	case "azure":
		namespace := os.Getenv("SERVICEBUS_NAMESPACE")
		queueName := os.Getenv("SERVICEBUS_QUEUE")
		if namespace == "" || queueName == "" {
			return nil, fmt.Errorf("CLOUD_PROVIDER=azure requires SERVICEBUS_NAMESPACE and SERVICEBUS_QUEUE")
		}
		pub, err := NewServiceBusPublisher(namespace, queueName)
		if err != nil {
			return nil, err
		}
		logger.Info("publisher_selected", "provider", "azure", "namespace", namespace, "queue", queueName)
		return pub, nil

	case "aws":
		queueURL := os.Getenv("SQS_QUEUE_URL")
		if queueURL == "" {
			return nil, fmt.Errorf("CLOUD_PROVIDER=aws requires SQS_QUEUE_URL")
		}
		pub, err := NewSQSPublisher(ctx, queueURL)
		if err != nil {
			return nil, err
		}
		logger.Info("publisher_selected", "provider", "aws", "queue_url", queueURL)
		return pub, nil

	case "":
		// Legacy/local behavior, unchanged: presence of SQS_QUEUE_URL
		// implies AWS; otherwise the dev log sink.
		if queueURL := os.Getenv("SQS_QUEUE_URL"); queueURL != "" {
			pub, err := NewSQSPublisher(ctx, queueURL)
			if err != nil {
				return nil, err
			}
			logger.Info("publisher_selected", "provider", "aws", "queue_url", queueURL)
			return pub, nil
		}
		logger.Warn("publisher_selected", "provider", "local", "reason", "no CLOUD_PROVIDER or SQS_QUEUE_URL set")
		return &LogPublisher{Logger: logger}, nil

	default:
		return nil, fmt.Errorf("unknown CLOUD_PROVIDER %q (want aws or azure)", provider)
	}
}
