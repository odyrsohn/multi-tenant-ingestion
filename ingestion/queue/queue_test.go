package queue

import (
	"context"
	"log/slog"
	"os"
	"testing"

	"github.com/Azure/azure-sdk-for-go/sdk/messaging/azservicebus"
)

type fakeSender struct {
	messages []*azservicebus.Message
	fail     bool
}

func (f *fakeSender) SendMessage(_ context.Context, m *azservicebus.Message, _ *azservicebus.SendMessageOptions) error {
	if f.fail {
		return context.DeadlineExceeded
	}
	f.messages = append(f.messages, m)
	return nil
}

func TestServiceBusPublisherAttachesTenantProperty(t *testing.T) {
	sender := &fakeSender{}
	pub := &ServiceBusPublisher{sender: sender}

	if err := pub.Publish(context.Background(), "acme", []byte(`{"x":1}`)); err != nil {
		t.Fatal(err)
	}
	if len(sender.messages) != 1 {
		t.Fatalf("want 1 message, got %d", len(sender.messages))
	}
	msg := sender.messages[0]
	if string(msg.Body) != `{"x":1}` {
		t.Fatalf("body mismatch: %s", msg.Body)
	}
	// tenant_id as application property == the SQS message attribute.
	if got := msg.ApplicationProperties["tenant_id"]; got != "acme" {
		t.Fatalf("tenant_id property: got %v", got)
	}
}

func TestServiceBusPublisherWrapsErrors(t *testing.T) {
	pub := &ServiceBusPublisher{sender: &fakeSender{fail: true}}
	if err := pub.Publish(context.Background(), "acme", nil); err == nil {
		t.Fatal("expected error from failing sender")
	}
}

// setEnv sets env vars for one test and restores the previous state.
func setEnv(t *testing.T, kv map[string]string) {
	t.Helper()
	for _, key := range []string{"CLOUD_PROVIDER", "SQS_QUEUE_URL", "SERVICEBUS_NAMESPACE", "SERVICEBUS_QUEUE"} {
		t.Setenv(key, "") // clear all selection inputs first
		os.Unsetenv(key)
	}
	for k, v := range kv {
		t.Setenv(k, v)
	}
}

func TestFromEnvLocalFallback(t *testing.T) {
	setEnv(t, nil)
	pub, err := FromEnv(context.Background(), slog.Default())
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := pub.(*LogPublisher); !ok {
		t.Fatalf("want LogPublisher fallback, got %T", pub)
	}
}

func TestFromEnvLegacySQSURLImpliesAWS(t *testing.T) {
	setEnv(t, map[string]string{"SQS_QUEUE_URL": "https://sqs.us-east-1.amazonaws.com/1/q"})
	pub, err := FromEnv(context.Background(), slog.Default())
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := pub.(*SQSPublisher); !ok {
		t.Fatalf("want SQSPublisher, got %T", pub)
	}
}

func TestFromEnvAWSRequiresQueueURL(t *testing.T) {
	setEnv(t, map[string]string{"CLOUD_PROVIDER": "aws"})
	if _, err := FromEnv(context.Background(), slog.Default()); err == nil {
		t.Fatal("CLOUD_PROVIDER=aws without SQS_QUEUE_URL must fail")
	}
}

func TestFromEnvAzureRequiresNamespaceAndQueue(t *testing.T) {
	setEnv(t, map[string]string{"CLOUD_PROVIDER": "azure"})
	if _, err := FromEnv(context.Background(), slog.Default()); err == nil {
		t.Fatal("CLOUD_PROVIDER=azure without SERVICEBUS_* must fail")
	}
	setEnv(t, map[string]string{"CLOUD_PROVIDER": "azure", "SERVICEBUS_NAMESPACE": "x.servicebus.windows.net"})
	if _, err := FromEnv(context.Background(), slog.Default()); err == nil {
		t.Fatal("missing SERVICEBUS_QUEUE must fail")
	}
}

func TestFromEnvUnknownProviderRejected(t *testing.T) {
	setEnv(t, map[string]string{"CLOUD_PROVIDER": "gcp"})
	if _, err := FromEnv(context.Background(), slog.Default()); err == nil {
		t.Fatal("unknown provider must be rejected, not silently defaulted")
	}
}
